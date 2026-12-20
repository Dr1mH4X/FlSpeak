//! 推流端流协调：发起/停止屏幕共享、观众审批、ICE 转发与踢出观众。

use std::collections::HashMap;

use audio::cues::SoundCueKind;
use tsclient_rs::stream::{
    JoinRequestCloseCause, JoinRequestEvent, JoinRequestState, PeerEvent, StreamError,
};

use super::super::*;
use super::backend::PumpGuard;
use super::*;
use crate::streams::{PublisherSignal, ice_candidate, publish_options, stream_error};

impl Actor {
    pub(in crate::actor) fn start_screen_share(
        &mut self,
        name: String,
        audio: bool,
        bitrate: u32,
        viewer_limit: u32,
        reply: oneshot::Sender<Result<(), SessionError>>,
    ) {
        if let Err(err) = self.connected() {
            reply_stream_err("start_screen_share", "", reply, err);
            return;
        }
        if self.self_channel_id == 0 {
            reply_stream_err("start_screen_share", "", reply, SessionError::NotInChannel);
            return;
        }
        let mut options = match publish_options(&name, audio, bitrate, viewer_limit) {
            Ok(options) => options,
            Err(err) => {
                reply_stream_err("start_screen_share", "", reply, err);
                return;
            }
        };
        let Some(session) = self.streams.session.as_ref() else {
            reply_stream_err("start_screen_share", "", reply, SessionError::NotConnected);
            return;
        };
        if session.publish.is_some() || session.starting_publish.is_some() {
            reply_stream_err(
                "start_screen_share",
                "",
                reply,
                SessionError::Stream("already publishing or starting a screen share".into()),
            );
            return;
        }
        tracing::info!(
            target: "session",
            audio,
            bitrate,
            viewer_limit,
            "starting screen share"
        );
        let publish_token = self.streams.next_stream_token();
        let abort = AbortSignal::new();
        options.abort = Some(abort.clone());
        let session = self.streams.session.as_mut().expect("checked above");
        session.starting_publish = Some(StartingPublish {
            token: publish_token,
            abort,
            viewer_limit,
        });
        let streams = Arc::clone(&session.streams);
        let signals = self.signals.clone();
        let epoch = self.connection_epoch;
        let stream_epoch = self.streams.stream_epoch();
        tokio::task::spawn_local(async move {
            let outcome = streams.publish(options).await;
            let _ = signals.send(SessionSignal::StartScreenShareResolved {
                epoch,
                stream_epoch,
                publish_token,
                outcome,
                reply,
            });
        });
    }

    pub(in crate::actor) fn handle_start_screen_share_resolved(
        &mut self,
        epoch: u64,
        stream_epoch: u64,
        publish_token: u64,
        outcome: Result<PublishedStreamHandle, StreamError>,
        reply: oneshot::Sender<Result<(), SessionError>>,
    ) {
        if epoch != self.connection_epoch || !self.streams.matches_epoch(stream_epoch) {
            if let Ok(published) = outcome {
                spawn_best_effort_stop(published, self.events.clone());
            }
            let err = if epoch != self.connection_epoch {
                SessionError::NotConnected
            } else {
                SessionError::Stream("screen share start was cancelled".into())
            };
            reply_stream_err("start_screen_share", "", reply, err);
            return;
        }
        let Some(session) = self.streams.session.as_mut() else {
            if let Ok(published) = outcome {
                spawn_best_effort_stop(published, self.events.clone());
            }
            reply_stream_err("start_screen_share", "", reply, SessionError::NotConnected);
            return;
        };
        let starting_limit = session
            .starting_publish
            .as_ref()
            .filter(|starting| starting.token == publish_token)
            .map(|starting| starting.viewer_limit);
        let Some(viewer_limit) = starting_limit.filter(|_| session.publish.is_none()) else {
            if let Ok(published) = outcome {
                spawn_best_effort_stop(published, self.events.clone());
            }
            reply_stream_err(
                "start_screen_share",
                "",
                reply,
                SessionError::Stream("screen share start was cancelled".into()),
            );
            return;
        };
        session.starting_publish = None;
        match outcome {
            Ok(published) => {
                let stream_id = published.id().to_string();
                let mut sub = published.subscribe();
                let signals = self.signals.clone();
                let pub_stream_id = stream_id.clone();
                let pub_task = tokio::task::spawn_local(async move {
                    while let Some(event) = sub.recv().await {
                        if signals
                            .send(SessionSignal::PublishedStreamEvent {
                                epoch,
                                stream_epoch,
                                stream_id: pub_stream_id.clone(),
                                event,
                            })
                            .is_err()
                        {
                            break;
                        }
                    }
                });
                session.publish = Some(ActivePublish {
                    stream: published,
                    viewer_limit,
                    requests: HashMap::new(),
                    viewers: HashMap::new(),
                    _task: PumpGuard(pub_task),
                });
                tracing::info!(
                    target: "session",
                    stream_id = %stream_id,
                    viewer_limit,
                    "screen share published"
                );
                self.emit(SessionEvent::ScreenSharePublished { stream_id });
                self.play_cue(SoundCueKind::StreamStart, false, false);
                let _ = reply.send(Ok(()));
            }
            Err(err) => {
                reply_stream_err("start_screen_share", "", reply, stream_error(err));
            }
        }
    }

    pub(in crate::actor) fn stop_screen_share(
        &mut self,
        reply: oneshot::Sender<Result<(), SessionError>>,
    ) {
        let Some(session) = self.streams.session.as_mut() else {
            let _ = reply.send(Ok(()));
            return;
        };
        if let Some(starting) = session.starting_publish.take() {
            starting.abort.abort();
        }
        let Some(publish) = session.publish.take() else {
            let _ = reply.send(Ok(()));
            return;
        };
        let stream = publish.stream.clone();
        drop(publish);
        tracing::info!(
            target: "session",
            stream_id = %stream.id(),
            cause = "user",
            "screen share stopped"
        );
        self.emit(SessionEvent::ScreenShareStopped);
        self.play_cue(SoundCueKind::StreamStop, false, false);
        if self.client.is_none() {
            let _ = reply.send(Ok(()));
            return;
        }
        let signals = self.signals.clone();
        let epoch = self.connection_epoch;
        let stream_epoch = self.streams.stream_epoch();
        tokio::task::spawn_local(async move {
            let outcome = stream.stop(0).await;
            let _ = signals.send(SessionSignal::StreamCommandFinished {
                epoch,
                stream_epoch,
                require_matching_epoch: false,
                outcome,
                reply,
            });
        });
    }

    pub(in crate::actor) fn respond_stream_join_request(
        &mut self,
        viewer_clid: i32,
        accept: bool,
        offer_sdp: String,
        reply: oneshot::Sender<Result<(), SessionError>>,
    ) {
        if let Err(err) = self.connected() {
            self.emit(SessionEvent::Log {
                level: "warn".into(),
                message: format!(
                    "failed to send respondjoinstreamrequest: viewer_clid={viewer_clid}, accept={accept}, error={err}"
                ),
            });
            let _ = reply.send(Err(err));
            return;
        }
        if accept && offer_sdp.trim().is_empty() {
            let err =
                SessionError::Stream("accepting a watch request requires an SDP offer".into());
            self.emit(SessionEvent::Log {
                level: "warn".into(),
                message: format!(
                    "failed to send respondjoinstreamrequest: viewer_clid={viewer_clid}, accept={accept}, error={err}"
                ),
            });
            let _ = reply.send(Err(err));
            return;
        }
        let Some(publish) = self
            .streams
            .session
            .as_mut()
            .and_then(|session| session.publish.as_mut())
        else {
            let err = SessionError::Stream("no active screen share publisher".into());
            self.emit(SessionEvent::Log {
                level: "warn".into(),
                message: format!(
                    "failed to send respondjoinstreamrequest: viewer_clid={viewer_clid}, accept={accept}, error={err}"
                ),
            });
            let _ = reply.send(Err(err));
            return;
        };
        let stream_id = publish.stream.id().to_string();
        let active_viewers = publish
            .viewers
            .keys()
            .filter(|&&clid| clid != viewer_clid)
            .count()
            + publish
                .requests
                .iter()
                .filter(|(clid, req)| **clid != viewer_clid && req.accepting)
                .count();
        let viewer_limit = publish.viewer_limit;
        if !publish.requests.contains_key(&viewer_clid) {
            let err = SessionError::Stream(
                "this client has not requested to watch the screen share".into(),
            );
            self.emit(SessionEvent::Log {
                level: "warn".into(),
                message: format!(
                    "failed to send respondjoinstreamrequest: stream_id={stream_id}, viewer_clid={viewer_clid}, accept={accept}, error={err}"
                ),
            });
            let _ = reply.send(Err(err));
            return;
        }
        if publish
            .requests
            .get(&viewer_clid)
            .is_some_and(|pending| pending.responding)
        {
            let err =
                SessionError::Stream("already responding to this viewer's join request".into());
            self.emit(SessionEvent::Log {
                level: "warn".into(),
                message: format!(
                    "failed to send respondjoinstreamrequest: stream_id={stream_id}, viewer_clid={viewer_clid}, accept={accept}, error={err}"
                ),
            });
            let _ = reply.send(Err(err));
            return;
        }
        if accept && viewer_limit > 0 && active_viewers >= viewer_limit as usize {
            let pending = publish
                .requests
                .remove(&viewer_clid)
                .expect("checked pending request exists");
            tokio::task::spawn_local(async move {
                let _ = pending.request.deny("").await;
            });
            let err = SessionError::Stream("screen share viewer limit reached".into());
            self.emit(SessionEvent::Log {
                level: "warn".into(),
                message: format!(
                    "rejecting respondjoinstreamrequest: stream_id={stream_id}, viewer_clid={viewer_clid}, viewer_limit={viewer_limit}, error={err}"
                ),
            });
            let _ = reply.send(Err(err));
            return;
        }
        let pending = publish
            .requests
            .get_mut(&viewer_clid)
            .expect("checked pending request exists");
        pending.responding = true;
        pending.accepting = accept;
        let request = pending.request.clone();
        let request_token = pending.token;
        self.emit(SessionEvent::Log {
            level: "info".into(),
            message: format!(
                "sending respondjoinstreamrequest: stream_id={stream_id}, viewer_clid={viewer_clid}, accept={accept}, offer_sdp_len={}",
                offer_sdp.len()
            ),
        });
        let signals = self.signals.clone();
        let epoch = self.connection_epoch;
        let stream_epoch = self.streams.stream_epoch();
        tokio::task::spawn_local(async move {
            let outcome = if accept {
                request.accept(&offer_sdp, "").await.map(Some)
            } else {
                request.deny("").await.map(|()| None)
            };
            let _ = signals.send(SessionSignal::StreamJoinResponseResolved(
                StreamJoinResponse {
                    epoch,
                    stream_epoch,
                    stream_id,
                    viewer_clid,
                    request_token,
                    accept,
                    outcome,
                    reply,
                },
            ));
        });
    }

    pub(in crate::actor) fn handle_stream_join_response_resolved(
        &mut self,
        response: StreamJoinResponse,
    ) {
        let StreamJoinResponse {
            epoch,
            stream_epoch,
            stream_id,
            viewer_clid,
            request_token,
            accept,
            outcome,
            reply,
        } = response;
        if let Err(ref err) = outcome {
            self.emit(SessionEvent::Log {
                level: "warn".into(),
                message: format!(
                    "failed to send respondjoinstreamrequest: stream_id={stream_id}, viewer_clid={viewer_clid}, accept={accept}, error={err}"
                ),
            });
        }
        if epoch != self.connection_epoch || !self.streams.matches_epoch(stream_epoch) {
            if let Ok(Some(peer)) = outcome {
                tokio::task::spawn_local(async move {
                    let _ = peer.close().await;
                });
            }
            let _ = reply.send(Err(if epoch != self.connection_epoch {
                SessionError::NotConnected
            } else {
                SessionError::Stream("screen share session has ended".into())
            }));
            return;
        }
        let has_matching_publish = self
            .streams
            .session
            .as_ref()
            .and_then(|session| session.publish.as_ref())
            .is_some_and(|publish| publish.stream.id() == stream_id);
        if !has_matching_publish {
            if let Ok(Some(peer)) = outcome {
                tokio::task::spawn_local(async move {
                    let _ = peer.close().await;
                });
            }
            let _ = reply.send(Err(SessionError::Stream(
                "no active screen share publisher".into(),
            )));
            return;
        }

        let still_pending = self
            .streams
            .session
            .as_ref()
            .and_then(|session| session.publish.as_ref())
            .and_then(|publish| publish.requests.get(&viewer_clid))
            .is_some_and(|pending| pending.token == request_token);
        if !still_pending {
            let result = match outcome {
                Ok(Some(peer)) => {
                    tokio::task::spawn_local(async move {
                        let _ = peer.kick(1).await;
                    });
                    Err(SessionError::Stream("watch request was cancelled".into()))
                }
                Ok(None) => {
                    if accept {
                        Err(SessionError::Stream("watch request was cancelled".into()))
                    } else {
                        Ok(())
                    }
                }
                Err(err) => {
                    if accept {
                        Err(SessionError::Stream("watch request was cancelled".into()))
                    } else {
                        Err(stream_error(err))
                    }
                }
            };
            let _ = reply.send(result);
            return;
        }

        match outcome {
            Ok(Some(peer)) => {
                if peer.closed() {
                    if let Some(publish) = self
                        .streams
                        .session
                        .as_mut()
                        .and_then(|session| session.publish.as_mut())
                    {
                        publish.requests.remove(&viewer_clid);
                    }
                    self.emit(SessionEvent::Log {
                        level: "warn".into(),
                        message: format!(
                            "viewer closed after respondjoinstreamrequest: stream_id={stream_id}, viewer_clid={viewer_clid}"
                        ),
                    });
                    self.emit(SessionEvent::StreamViewerLeft {
                        stream_id,
                        viewer_clid,
                    });
                    let _ = reply.send(Err(SessionError::Stream(
                        "viewer left the screen share".into(),
                    )));
                    return;
                }
                let peer_token = self.streams.next_stream_token();
                let mut sub = peer.subscribe();
                let signals = self.signals.clone();
                let peer_stream_id = peer.stream_id().to_string();
                let peer_task = tokio::task::spawn_local(async move {
                    while let Some(event) = sub.recv().await {
                        if signals
                            .send(SessionSignal::PublisherPeerEvent {
                                epoch,
                                stream_epoch,
                                stream_id: peer_stream_id.clone(),
                                viewer_clid,
                                token: peer_token,
                                event,
                            })
                            .is_err()
                        {
                            break;
                        }
                    }
                });
                let mut viewer_joined = false;
                if let Some(publish) = self
                    .streams
                    .session
                    .as_mut()
                    .and_then(|session| session.publish.as_mut())
                    .filter(|publish| publish.stream.id() == stream_id)
                {
                    publish.requests.remove(&viewer_clid);
                    publish.viewers.insert(
                        viewer_clid,
                        AcceptedViewer {
                            token: peer_token,
                            peer,
                            _task: PumpGuard(peer_task),
                        },
                    );
                    viewer_joined = true;
                }
                if viewer_joined {
                    self.play_cue(SoundCueKind::StreamJoin, false, false);
                }
                let _ = reply.send(Ok(()));
            }
            Ok(None) => {
                if let Some(publish) = self
                    .streams
                    .session
                    .as_mut()
                    .and_then(|session| session.publish.as_mut())
                {
                    publish.requests.remove(&viewer_clid);
                }
                let _ = reply.send(Ok(()));
            }
            Err(err) => {
                let mut removed_terminal = false;
                if let Some(publish) = self
                    .streams
                    .session
                    .as_mut()
                    .and_then(|session| session.publish.as_mut())
                    && let Some(pending) = publish.requests.get_mut(&viewer_clid)
                    && pending.token == request_token
                {
                    if pending.request.state() == JoinRequestState::Pending {
                        pending.responding = false;
                        pending.accepting = false;
                    } else {
                        publish.requests.remove(&viewer_clid);
                        removed_terminal = true;
                    }
                }
                if removed_terminal {
                    self.emit(SessionEvent::StreamViewerLeft {
                        stream_id,
                        viewer_clid,
                    });
                }
                let _ = reply.send(Err(stream_error(err)));
            }
        }
    }

    pub(in crate::actor) fn send_publisher_ice_candidate(
        &self,
        viewer_clid: i32,
        sdp: String,
        mid: Option<String>,
        m_line: Option<i32>,
        reply: oneshot::Sender<Result<(), SessionError>>,
    ) {
        if let Err(err) = self.connected() {
            self.emit(SessionEvent::Log {
                level: "warn".into(),
                message: format!(
                    "failed to send iceCandidate: viewer_clid={viewer_clid}, error={err}"
                ),
            });
            let _ = reply.send(Err(err));
            return;
        }
        let Some(publish) = self
            .streams
            .session
            .as_ref()
            .and_then(|session| session.publish.as_ref())
        else {
            let err = SessionError::Stream("no active screen share publisher".into());
            self.emit(SessionEvent::Log {
                level: "warn".into(),
                message: format!(
                    "failed to send iceCandidate: viewer_clid={viewer_clid}, error={err}"
                ),
            });
            let _ = reply.send(Err(err));
            return;
        };
        let stream_id = publish.stream.id().to_string();
        let peer = match publish.viewers.get(&viewer_clid) {
            Some(accepted) => accepted.peer.clone(),
            None if publish.requests.contains_key(&viewer_clid) => {
                let err = SessionError::Stream(
                    "viewer has not completed the join handshake; cannot send signaling".into(),
                );
                self.emit(SessionEvent::Log {
                    level: "warn".into(),
                    message: format!(
                        "failed to send iceCandidate: stream_id={stream_id}, viewer_clid={viewer_clid}, error={err}"
                    ),
                });
                let _ = reply.send(Err(err));
                return;
            }
            None => {
                let err = SessionError::Stream(
                    "signaling target is not a viewer of the current stream".into(),
                );
                self.emit(SessionEvent::Log {
                    level: "warn".into(),
                    message: format!(
                        "failed to send iceCandidate: stream_id={stream_id}, viewer_clid={viewer_clid}, error={err}"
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
                        "failed to send iceCandidate: stream_id={stream_id}, viewer_clid={viewer_clid}, error={err}"
                    ),
                });
                let _ = reply.send(Err(err));
                return;
            }
        };
        self.emit(SessionEvent::Log {
            level: "info".into(),
            message: format!(
                "sending iceCandidate: stream_id={stream_id}, viewer_clid={viewer_clid}, {}",
                candidate_summary(&cand)
            ),
        });
        let signals = self.signals.clone();
        let events = self.events.clone();
        let epoch = self.connection_epoch;
        let stream_epoch = self.streams.stream_epoch();
        tokio::task::spawn_local(async move {
            let outcome = peer.send_candidate(&cand).await;
            if let Err(ref err) = outcome {
                emit(
                    &events,
                    SessionEvent::Log {
                        level: "warn".into(),
                        message: format!(
                            "failed to send iceCandidate: stream_id={stream_id}, viewer_clid={viewer_clid}, error={err}"
                        ),
                    },
                );
            }
            let _ = signals.send(SessionSignal::StreamCommandFinished {
                epoch,
                stream_epoch,
                require_matching_epoch: true,
                outcome,
                reply,
            });
        });
    }

    pub(in crate::actor) fn kick_stream_viewer(
        &mut self,
        viewer_clid: i32,
        reply: oneshot::Sender<Result<(), SessionError>>,
    ) {
        if let Err(err) = self.connected() {
            reply_stream_err("kick_stream_viewer", "", reply, err);
            return;
        }
        let stream_epoch = self.streams.stream_epoch();
        let Some(publish) = self
            .streams
            .session
            .as_mut()
            .and_then(|session| session.publish.as_mut())
        else {
            reply_stream_err(
                "kick_stream_viewer",
                "",
                reply,
                SessionError::Stream("no active screen share publisher".into()),
            );
            return;
        };
        let stream_id = publish.stream.id().to_string();
        let signals = self.signals.clone();
        let epoch = self.connection_epoch;
        if let Some(accepted) = publish.viewers.remove(&viewer_clid) {
            drop(accepted._task);
            tracing::info!(
                target: "session",
                stream_id = %stream_id,
                viewer_clid,
                "kicked screen share viewer"
            );
            self.emit(SessionEvent::StreamViewerLeft {
                stream_id: stream_id.clone(),
                viewer_clid,
            });
            tokio::task::spawn_local(async move {
                let outcome = accepted.peer.kick(1).await;
                if let Err(ref err) = outcome {
                    tracing::warn!(
                        target: "session",
                        stream_id = %stream_id,
                        viewer_clid,
                        error = %err,
                        "failed to kick screen share viewer"
                    );
                }
                let _ = signals.send(SessionSignal::StreamCommandFinished {
                    epoch,
                    stream_epoch,
                    require_matching_epoch: false,
                    outcome,
                    reply,
                });
            });
            return;
        }
        if let Some(pending) = publish.requests.remove(&viewer_clid) {
            drop(pending._task);
            tracing::info!(
                target: "session",
                stream_id = %stream_id,
                viewer_clid,
                "denied pending screen share viewer"
            );
            self.emit(SessionEvent::StreamViewerLeft {
                stream_id: stream_id.clone(),
                viewer_clid,
            });
            if pending.responding {
                let _ = reply.send(Ok(()));
                return;
            }
            tokio::task::spawn_local(async move {
                let outcome = pending.request.deny("").await;
                if let Err(ref err) = outcome {
                    tracing::warn!(
                        target: "session",
                        stream_id = %stream_id,
                        viewer_clid,
                        error = %err,
                        "failed to deny screen share viewer"
                    );
                }
                let _ = signals.send(SessionSignal::StreamCommandFinished {
                    epoch,
                    stream_epoch,
                    require_matching_epoch: false,
                    outcome,
                    reply,
                });
            });
            return;
        }
        reply_stream_err(
            "kick_stream_viewer",
            &stream_id,
            reply,
            SessionError::Stream("target client is not a viewer of the current stream".into()),
        );
    }

    pub(in crate::actor) fn handle_published_stream_event(
        &mut self,
        stream_id: String,
        event: PublishedEvent,
    ) {
        match event {
            PublishedEvent::Request(request) => {
                self.handle_published_stream_request(stream_id, request);
            }
            PublishedEvent::Ended => {
                let is_current = self
                    .streams
                    .session
                    .as_ref()
                    .and_then(|session| session.publish.as_ref())
                    .is_some_and(|publish| publish.stream.id() == stream_id);
                if !is_current {
                    return;
                }
                if let Some(session) = self.streams.session.as_mut() {
                    session.publish = None;
                }
                tracing::info!(
                    target: "session",
                    stream_id = %stream_id,
                    cause = "server_terminated",
                    "screen share stopped"
                );
                self.emit(SessionEvent::ScreenShareStopped);
                self.play_cue(SoundCueKind::StreamStop, false, false);
            }
        }
    }

    fn handle_published_stream_request(&mut self, stream_id: String, request: JoinRequestHandle) {
        let viewer_clid = request.viewer_client_id();
        // 同一个 viewer_clid 重新发起请求时，旧 PeerEvent::Closed 可能还留在信号队列中；
        // 先清理旧会话并通知前端关闭，再注册新请求，避免迟到的 Closed 误删新会话。
        let (replaced_viewer, replaced_request) = {
            let Some(publish) = self
                .streams
                .session
                .as_mut()
                .and_then(|session| session.publish.as_mut())
                .filter(|publish| publish.stream.id() == stream_id)
            else {
                return;
            };
            (
                publish.viewers.remove(&viewer_clid),
                publish.requests.remove(&viewer_clid),
            )
        };
        let replaced = replaced_viewer.is_some() || replaced_request.is_some();
        drop(replaced_viewer);
        drop(replaced_request);

        self.emit(SessionEvent::Log {
            level: "info".into(),
            message: format!(
                "received notifyjoinstreamrequest: stream_id={stream_id}, viewer_clid={viewer_clid}, replaced={replaced}"
            ),
        });
        if replaced {
            self.emit(SessionEvent::StreamViewerLeft {
                stream_id: stream_id.clone(),
                viewer_clid,
            });
        }

        let token = self.streams.next_stream_token();
        let mut sub = request.subscribe();
        let signals = self.signals.clone();
        let epoch = self.connection_epoch;
        let stream_epoch = self.streams.stream_epoch();
        let req_stream_id = stream_id.clone();
        let req_task = tokio::task::spawn_local(async move {
            if let Some(JoinRequestEvent::Closed { cause }) = sub.recv().await {
                let _ = signals.send(SessionSignal::JoinRequestClosed {
                    epoch,
                    stream_epoch,
                    stream_id: req_stream_id,
                    viewer_clid,
                    token,
                    cause,
                });
            }
        });
        if let Some(session) = self.streams.session.as_mut()
            && let Some(publish) = session.publish.as_mut()
            && publish.stream.id() == stream_id
        {
            publish.requests.insert(
                viewer_clid,
                PendingViewerRequest {
                    token,
                    request,
                    responding: false,
                    accepting: false,
                    _task: PumpGuard(req_task),
                },
            );
            self.emit(SessionEvent::StreamViewerJoinRequested {
                stream_id,
                viewer_clid,
            });
        }
    }

    pub(in crate::actor) fn handle_join_request_closed(
        &mut self,
        stream_id: String,
        viewer_clid: i32,
        token: u64,
        _cause: JoinRequestCloseCause,
    ) {
        let Some(publish) = self
            .streams
            .session
            .as_mut()
            .and_then(|session| session.publish.as_mut())
            .filter(|publish| publish.stream.id() == stream_id)
        else {
            return;
        };
        if publish
            .requests
            .get(&viewer_clid)
            .is_some_and(|pending| pending.token == token)
        {
            publish.requests.remove(&viewer_clid);
            self.emit(SessionEvent::StreamViewerLeft {
                stream_id,
                viewer_clid,
            });
        }
    }

    pub(in crate::actor) fn handle_publisher_peer_event(
        &mut self,
        stream_id: String,
        viewer_clid: i32,
        token: u64,
        event: PeerEvent,
    ) {
        let Some(publish) = self
            .streams
            .session
            .as_mut()
            .and_then(|session| session.publish.as_mut())
            .filter(|publish| publish.stream.id() == stream_id)
        else {
            return;
        };
        if !publish
            .viewers
            .get(&viewer_clid)
            .is_some_and(|viewer| viewer.token == token)
        {
            return;
        }
        match event {
            PeerEvent::Answer(sdp) => {
                self.emit(SessionEvent::Log {
                    level: "info".into(),
                    message: format!(
                        "received publisher viewer signaling: stream_id={stream_id}, viewer_clid={viewer_clid}, type=Answer, sdp_len={}",
                        sdp.len()
                    ),
                });
                self.emit(SessionEvent::PublisherSignalReceived {
                    stream_id,
                    viewer_clid,
                    signal: PublisherSignal::Answer { sdp },
                });
            }
            PeerEvent::Candidate(cand) => {
                self.emit(SessionEvent::Log {
                    level: "info".into(),
                    message: format!(
                        "received publisher viewer signaling: stream_id={stream_id}, viewer_clid={viewer_clid}, type=iceCandidate, {}",
                        candidate_summary(&cand)
                    ),
                });
                self.emit(SessionEvent::PublisherSignalReceived {
                    stream_id,
                    viewer_clid,
                    signal: PublisherSignal::IceCandidate {
                        sdp: cand.candidate,
                        mid: cand.sdp_mid,
                        m_line: cand.sdp_m_line_index.map(i32::from),
                    },
                });
            }
            PeerEvent::Closed(closed) => {
                if publish.viewers.remove(&viewer_clid).is_some() {
                    self.emit(SessionEvent::Log {
                        level: "info".into(),
                        message: format!(
                            "publisher viewer session closed: stream_id={stream_id}, viewer_clid={viewer_clid}, cause={:?}",
                            closed.cause
                        ),
                    });
                    self.emit(SessionEvent::StreamViewerLeft {
                        stream_id,
                        viewer_clid,
                    });
                }
            }
            PeerEvent::Offer(_) | PeerEvent::Signal(_) => {}
        }
    }
}
