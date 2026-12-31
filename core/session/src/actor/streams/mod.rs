//! Actor 与 `tsclient_rs::stream::Streams` 的桥接：`ActiveStreamSession` 持有观看与本地推流句柄。

mod backend;
mod publish;
#[cfg(test)]
mod tests;
mod viewer;

use std::cell::RefCell;
use std::collections::HashMap;
use std::rc::Rc;
use std::sync::Arc;

use audio::cues::SoundCueKind;
use tokio::sync::watch;
use tsclient_rs::AbortSignal;
use tsclient_rs::stream::{
    IceCandidate, JoinRequestState, StreamError, StreamInfo, Streams, StreamsEvent, StreamsOptions,
};

use super::*;
use crate::streams::{StreamEndReason, project_channel_streams, stream_error};

#[cfg(test)]
use backend::{
    JoinRequestBackend, PublishedStreamBackend, StreamEventSource, ViewerPeerBackend,
    WatchedStreamBackend,
};
pub(crate) use backend::{
    JoinRequestHandle, PublishedEvent, PublishedStreamHandle, StreamViewHandle, ViewerPeerHandle,
};
use backend::{PumpGuard, StreamSessionBackend, TsStreams};

fn candidate_summary(cand: &IceCandidate) -> String {
    let mid = cand.sdp_mid.as_deref().unwrap_or("-");
    let m_line = cand
        .sdp_m_line_index
        .map_or_else(|| "-".to_string(), |idx| idx.to_string());
    format!("mid={mid}, m_line={m_line}")
}

struct ActiveWatch {
    id: u64,
    stream_id: String,
    source_clid: i32,
    phase: WatchPhase,
}

enum WatchPhase {
    Joining {
        abort: AbortSignal,
        done: watch::Receiver<bool>,
        settled_view: Rc<RefCell<Option<StreamViewHandle>>>,
    },
    Active {
        view: StreamViewHandle,
        _task: PumpGuard,
    },
}

struct StartingPublish {
    token: u64,
    abort: AbortSignal,
    viewer_limit: u32,
}

struct PendingViewerRequest {
    token: u64,
    request: JoinRequestHandle,
    responding: bool,
    accepting: bool,
    _task: PumpGuard,
}

struct AcceptedViewer {
    token: u64,
    peer: ViewerPeerHandle,
    _task: PumpGuard,
}

struct ActivePublish {
    stream: PublishedStreamHandle,
    viewer_limit: u32,
    requests: HashMap<i32, PendingViewerRequest>,
    viewers: HashMap<i32, AcceptedViewer>,
    _task: PumpGuard,
}

/// 单次连接生命周期内的屏幕共享会话状态。
struct ActiveStreamSession {
    streams: Arc<dyn StreamSessionBackend>,
    watch: Option<ActiveWatch>,
    starting_publish: Option<StartingPublish>,
    publish: Option<ActivePublish>,
    pending_watch_cleanups: HashMap<String, watch::Receiver<bool>>,
    unsupported_logged: bool,
    _bus_task: PumpGuard,
}

/// 屏幕共享会话、频道流投影缓存与成员频道映射状态。
#[derive(Default)]
pub(super) struct StreamCoordinatorState {
    session: Option<ActiveStreamSession>,
    stream_epoch: u64,
    client_channels: HashMap<i32, u64>,
    last_streams_state: (Vec<StreamView>, Option<String>),
    next_watch_id: u64,
    next_stream_token: u64,
}

impl StreamCoordinatorState {
    pub(super) fn stream_epoch(&self) -> u64 {
        self.stream_epoch
    }

    pub(super) fn matches_epoch(&self, stream_epoch: u64) -> bool {
        self.stream_epoch == stream_epoch
    }

    pub(super) fn next_watch_id(&mut self) -> u64 {
        self.next_watch_id = self.next_watch_id.wrapping_add(1);
        self.next_watch_id
    }

    pub(super) fn next_stream_token(&mut self) -> u64 {
        self.next_stream_token = self.next_stream_token.wrapping_add(1);
        if self.next_stream_token == 0 {
            self.next_stream_token = 1;
        }
        self.next_stream_token
    }

    fn install_session(&mut self, session: ActiveStreamSession) {
        self.stream_epoch = self.stream_epoch.wrapping_add(1);
        self.session = Some(session);
    }

    pub(super) fn record_client_channel(&mut self, clid: i32, channel_id: u64) {
        if channel_id != 0 {
            self.client_channels.insert(clid, channel_id);
        } else {
            self.client_channels.remove(&clid);
        }
    }

    pub(super) fn remove_client_channel(&mut self, clid: i32) {
        self.client_channels.remove(&clid);
    }

    pub(super) fn sync_client_channels(&mut self, clients: &[ClientView]) {
        self.client_channels.clear();
        for client in clients {
            if client.channel_id != 0 {
                self.client_channels.insert(client.id, client.channel_id);
            }
        }
    }

    pub(super) fn cached_client_channel(&self, clid: i32) -> Option<u64> {
        self.client_channels.get(&clid).copied()
    }

    pub(super) fn has_active_publish(&self) -> bool {
        self.session
            .as_ref()
            .is_some_and(|session| session.publish.is_some() || session.starting_publish.is_some())
    }

    pub(super) fn had_active_watch(&self) -> bool {
        self.last_streams_state.1.is_some()
    }

    pub(super) fn last_streams_state(&self) -> (Vec<StreamView>, Option<String>) {
        self.last_streams_state.clone()
    }

    pub(super) fn contains_channel_stream(&self, stream_id: &str) -> bool {
        self.last_streams_state
            .0
            .iter()
            .any(|stream| stream.id == stream_id)
    }

    pub(super) fn update_streams_view(
        &mut self,
        next: (Vec<StreamView>, Option<String>),
    ) -> Option<(Vec<StreamView>, Option<String>)> {
        if next != self.last_streams_state {
            self.last_streams_state = next.clone();
            Some(next)
        } else {
            None
        }
    }

    pub(super) fn reset_on_disconnect(
        &mut self,
        reason: StreamEndReason,
        events: &broadcast::Sender<SessionEvent>,
    ) {
        self.stream_epoch = self.stream_epoch.wrapping_add(1);
        self.client_channels.clear();
        self.client_channels.shrink_to_fit();
        if let Some(mut session) = self.session.take() {
            if let Some(watch) = session.watch.take() {
                if let WatchPhase::Joining {
                    abort,
                    done,
                    settled_view,
                } = watch.phase
                {
                    let _ = cancel_joining_watch(abort, done, settled_view, events.clone());
                }
                tracing::info!(
                    target: "session",
                    stream_id = %watch.stream_id,
                    reason = ?reason,
                    "left screen share"
                );
                emit(
                    events,
                    SessionEvent::StreamEnded {
                        stream_id: watch.stream_id,
                        reason,
                    },
                );
            }
            if let Some(starting) = session.starting_publish.take() {
                starting.abort.abort();
            }
            if let Some(publish) = session.publish.take() {
                tracing::info!(
                    target: "session",
                    stream_id = %publish.stream.id(),
                    cause = "disconnected",
                    "screen share stopped"
                );
                emit(events, SessionEvent::ScreenShareStopped);
            }
            session.streams.dispose();
        }
        if self.update_streams_view((Vec::new(), None)).is_some() {
            emit(
                events,
                SessionEvent::Streams {
                    streams: Vec::new(),
                    watching: None,
                },
            );
        }
    }

    pub(super) fn reset_on_channel_change(
        &mut self,
        prev_channel: u64,
        next_channel: u64,
        self_client_id: Option<i32>,
        events: &broadcast::Sender<SessionEvent>,
    ) {
        if let Some(self_id) = self_client_id {
            self.record_client_channel(self_id, next_channel);
        }
        if prev_channel != 0 && prev_channel != next_channel {
            self.stream_epoch = self.stream_epoch.wrapping_add(1);
            self.end_active_watch_best_effort(StreamEndReason::SelfMoved, events);
            if let Some(session) = self.session.as_mut() {
                if let Some(starting) = session.starting_publish.take() {
                    starting.abort.abort();
                }
                if let Some(publish) = session.publish.take() {
                    let stream = publish.stream.clone();
                    drop(publish);
                    tracing::info!(
                        target: "session",
                        stream_id = %stream.id(),
                        cause = "channel_switch",
                        "screen share stopped"
                    );
                    emit(events, SessionEvent::ScreenShareStopped);
                    spawn_best_effort_stop(stream, events.clone());
                }
            }
        }
    }

    pub(super) fn end_active_watch_best_effort(
        &mut self,
        reason: StreamEndReason,
        events: &broadcast::Sender<SessionEvent>,
    ) {
        let Some(watch) = self
            .session
            .as_mut()
            .and_then(|session| session.watch.take())
        else {
            return;
        };
        let stream_id = watch.stream_id;
        let cleanup = match watch.phase {
            WatchPhase::Joining {
                abort,
                done,
                settled_view,
            } => cancel_joining_watch(abort, done, settled_view, events.clone()),
            WatchPhase::Active { view, _task } => {
                drop(_task);
                spawn_best_effort_leave_notifying(view, events.clone())
            }
        };
        if let Some(session) = self.session.as_mut() {
            session.record_watch_cleanup(&stream_id, cleanup);
        }
        tracing::info!(
            target: "session",
            stream_id = %stream_id,
            reason = ?reason,
            "left screen share"
        );
        emit(events, SessionEvent::StreamEnded { stream_id, reason });
    }
}

impl ActiveStreamSession {
    fn infos(&self) -> Vec<StreamInfo> {
        self.streams.list()
    }

    fn get_info(&self, id: &str) -> Option<StreamInfo> {
        self.streams.get(id)
    }

    fn record_watch_cleanup(&mut self, stream_id: &str, rx: watch::Receiver<bool>) {
        self.pending_watch_cleanups
            .retain(|_, done| !*done.borrow());
        self.pending_watch_cleanups
            .insert(stream_id.to_string(), rx);
    }
}

fn spawn_best_effort_leave_notifying(
    view: StreamViewHandle,
    events: broadcast::Sender<SessionEvent>,
) -> watch::Receiver<bool> {
    let (closed_tx, closed_rx) = watch::channel(false);
    tokio::task::spawn_local(async move {
        let stream_id = view.stream_id().to_string();
        let mut fut = std::pin::pin!(view.leave());
        // 先推进到首个 await（完成本地 on_closed 并从 Streams::watching 移除），再放行后续重看。
        let first_res = std::future::poll_fn(|cx| match fut.as_mut().poll(cx) {
            std::task::Poll::Ready(res) => std::task::Poll::Ready(Some(res)),
            std::task::Poll::Pending => std::task::Poll::Ready(None),
        })
        .await;
        let _ = closed_tx.send(true);
        let res = match first_res {
            Some(res) => res,
            None => fut.await,
        };
        if let Err(err) = res
            && !err.is_not_connected()
        {
            tracing::warn!(
                target: "session",
                op = "leave_stream",
                stream_id = %stream_id,
                error = %err,
                "failed to leave screen share"
            );
            emit(
                &events,
                SessionEvent::Log {
                    level: "warn".into(),
                    message: format!("failed to leave screen share {stream_id}: {err}"),
                },
            );
        }
    });
    closed_rx
}

pub(super) fn stream_error_code(err: &SessionError) -> &'static str {
    match err {
        SessionError::ScreenShareUnsupported => "screen_share_unsupported",
        SessionError::NotConnected => "not_connected",
        SessionError::NotInChannel => "not_in_channel",
        SessionError::Timeout => "timeout",
        SessionError::Stream(_) => "stream_error",
        _ => "protocol_error",
    }
}

/// 命令失败回送前先落盘 WARN，携带操作名、关联流 id 与稳定错误码。
fn reply_stream_err(
    op: &'static str,
    stream_id: &str,
    reply: oneshot::Sender<Result<(), SessionError>>,
    err: SessionError,
) {
    tracing::warn!(
        target: "session",
        op,
        stream_id = %stream_id,
        code = stream_error_code(&err),
        error = %err,
        "screen share command failed"
    );
    let _ = reply.send(Err(err));
}

fn spawn_best_effort_stop(stream: PublishedStreamHandle, events: broadcast::Sender<SessionEvent>) {
    tokio::task::spawn_local(async move {
        if let Err(err) = stream.stop(0).await
            && !err.is_not_connected()
        {
            tracing::warn!(
                target: "session",
                op = "stop_screen_share",
                stream_id = %stream.id(),
                error = %err,
                "failed to stop screen share"
            );
            emit(
                &events,
                SessionEvent::Log {
                    level: "warn".into(),
                    message: format!("failed to stop screen share {}: {err}", stream.id()),
                },
            );
        }
    });
}

fn cancel_joining_watch(
    abort: AbortSignal,
    done: watch::Receiver<bool>,
    settled_view: Rc<RefCell<Option<StreamViewHandle>>>,
    events: broadcast::Sender<SessionEvent>,
) -> watch::Receiver<bool> {
    abort.abort();
    if let Some(view) = settled_view.borrow_mut().take() {
        return spawn_best_effort_leave_notifying(view, events);
    }
    done
}

#[derive(Debug)]
pub(crate) struct StreamCommandFinish {
    pub(super) op: &'static str,
    pub(super) stream_id: String,
    pub(super) epoch: u64,
    pub(super) stream_epoch: u64,
    pub(super) require_matching_epoch: bool,
    pub(super) outcome: Result<(), StreamError>,
    pub(super) reply: oneshot::Sender<Result<(), SessionError>>,
}

impl Actor {
    /// 为新建立的 `Client` 挂接 `tsclient_rs::stream::Streams` 并开始转发流事件。
    pub(super) fn init_stream_session(&mut self, client: &Client) {
        let streams = Streams::new(
            client,
            StreamsOptions {
                remember_denied: false,
            },
        );
        self.install_stream_session(Arc::new(TsStreams(streams)));
    }

    fn install_stream_session(&mut self, streams: Arc<dyn StreamSessionBackend>) {
        let mut sub = streams.subscribe();
        let signals = self.signals.clone();
        let epoch = self.connection_epoch;
        let bus_task = tokio::task::spawn_local(async move {
            while let Some(event) = sub.recv().await {
                if signals
                    .send(SessionSignal::StreamsBusEvent { epoch, event })
                    .is_err()
                {
                    break;
                }
            }
        });
        self.streams.install_session(ActiveStreamSession {
            streams,
            watch: None,
            starting_publish: None,
            publish: None,
            pending_watch_cleanups: HashMap::new(),
            unsupported_logged: false,
            _bus_task: PumpGuard(bus_task),
        });
        self.sync_streams_view();
    }

    pub(super) fn record_client_channel(&mut self, clid: i32, channel_id: u64) {
        self.streams.record_client_channel(clid, channel_id);
    }

    pub(super) fn remove_client_channel(&mut self, clid: i32) {
        self.streams.remove_client_channel(clid);
    }

    pub(super) fn sync_client_channels_from_snapshot(&mut self, clients: &[ClientView]) {
        self.streams.sync_client_channels(clients);
    }

    fn client_channel(&self, clid: i32) -> Option<u64> {
        if Some(clid) == self.self_client_id {
            return (self.self_channel_id != 0).then_some(self.self_channel_id);
        }
        self.streams
            .cached_client_channel(clid)
            .filter(|channel| *channel != 0)
            .or_else(|| {
                self.client
                    .as_ref()
                    .and_then(|client| client.view().client(clid))
                    .map(|info| info.channel_id)
                    .filter(|channel| *channel != 0)
            })
            .or_else(|| self.directory.snapshot_client_channel(clid))
    }

    /// 根据全服已发现流与当前频道成员关系重新投影 `SessionView.streams`，仅在变化时广播。
    pub(super) fn sync_streams_view(&mut self) {
        let next = match &self.streams.session {
            Some(session) => {
                let infos = session.infos();
                let streams = project_channel_streams(
                    &infos,
                    self.self_channel_id,
                    self.self_client_id,
                    |clid| self.client_channel(clid),
                );
                let watching = session.watch.as_ref().map(|watch| watch.stream_id.clone());
                (streams, watching)
            }
            None => (Vec::new(), None),
        };
        let was_watching = self.streams.had_active_watch();
        if let Some((streams, watching)) = self.streams.update_streams_view(next) {
            if !self.power.is_deep_sleep()
                || was_watching
                || watching.is_some()
                || self.streams.has_active_publish()
            {
                self.power.clear_streams_dirty();
                self.emit(SessionEvent::Streams { streams, watching });
            } else {
                self.power.mark_streams_dirty();
                let (streams, watching) = if matches!(self.state, SessionState::Connected { .. }) {
                    (streams, watching)
                } else {
                    (Vec::new(), None)
                };
                self.hydration.update(|snap| {
                    snap.streams = streams;
                    snap.watching_stream_id = watching;
                });
            }
        }
    }

    /// 自己切换频道后中止跨频道观看/推流，并直接将目标频道内已发现的流投影给 UI。
    pub(super) fn on_stream_self_channel_changed(&mut self, prev_channel: u64, next_channel: u64) {
        self.streams.reset_on_channel_change(
            prev_channel,
            next_channel,
            self.self_client_id,
            &self.events,
        );
        self.sync_streams_view();
    }

    pub(super) fn on_stream_peer_moved(&mut self, peer_clid: i32, channel_id: u64) {
        self.record_client_channel(peer_clid, channel_id);
        let watched_left_channel = self
            .streams
            .session
            .as_ref()
            .and_then(|session| session.watch.as_ref())
            .is_some_and(|watch| watch.source_clid == peer_clid)
            && channel_id != self.self_channel_id;
        if watched_left_channel {
            self.streams
                .end_active_watch_best_effort(StreamEndReason::SourceMoved, &self.events);
            self.play_cue(SoundCueKind::StreamStop, false, false);
        }
        self.sync_streams_view();
    }

    pub(super) fn on_stream_peer_left(&mut self, peer_clid: i32) {
        self.remove_client_channel(peer_clid);
        let watched_left = self
            .streams
            .session
            .as_ref()
            .and_then(|session| session.watch.as_ref())
            .is_some_and(|watch| watch.source_clid == peer_clid);
        if watched_left {
            self.streams
                .end_active_watch_best_effort(StreamEndReason::SourceLeft, &self.events);
            self.play_cue(SoundCueKind::StreamStop, false, false);
        }
        if let Some(session) = self.streams.session.as_mut()
            && let Some(publish) = session.publish.as_mut()
        {
            let stream_id = publish.stream.id().to_string();
            let removed = publish.requests.remove(&peer_clid).is_some()
                | publish.viewers.remove(&peer_clid).is_some();
            if removed {
                self.emit(SessionEvent::StreamViewerLeft {
                    stream_id,
                    viewer_clid: peer_clid,
                });
            }
        }
        self.sync_streams_view();
    }

    pub(super) fn handle_stream_command_finished(&self, finished: StreamCommandFinish) {
        let StreamCommandFinish {
            op,
            stream_id,
            epoch,
            stream_epoch,
            require_matching_epoch,
            outcome,
            reply,
        } = finished;
        if epoch != self.connection_epoch {
            reply_stream_err(op, &stream_id, reply, SessionError::NotConnected);
            return;
        }
        if require_matching_epoch && !self.streams.matches_epoch(stream_epoch) {
            let err = match outcome {
                Err(err) => stream_error(err),
                Ok(()) => SessionError::Stream("screen share session has ended".into()),
            };
            reply_stream_err(op, &stream_id, reply, err);
            return;
        }
        match outcome.map_err(stream_error) {
            Ok(()) => {
                let _ = reply.send(Ok(()));
            }
            Err(err) => reply_stream_err(op, &stream_id, reply, err),
        }
    }

    pub(super) fn handle_streams_bus_event(&mut self, event: StreamsEvent) {
        match event {
            StreamsEvent::Started(info) => {
                let roster_ready = self.self_channel_id != 0
                    && self.channel_roster_channel_id == self.self_channel_id;
                let is_peer = Some(info.client_id) != self.self_client_id;
                let stream_id = info.id.clone();
                let was_in_channel = self.streams.contains_channel_stream(&stream_id);
                self.emit(SessionEvent::Log {
                    level: "debug".into(),
                    message: format!(
                        "discovered or updated screen share: id={}, clid={}, name={}",
                        info.id, info.client_id, info.name
                    ),
                });
                self.sync_streams_view();
                if is_peer
                    && roster_ready
                    && !was_in_channel
                    && self.streams.contains_channel_stream(&stream_id)
                {
                    self.play_cue(SoundCueKind::StreamStart, false, false);
                }
            }
            StreamsEvent::Updated(info) => {
                self.emit(SessionEvent::Log {
                    level: "debug".into(),
                    message: format!(
                        "discovered or updated screen share: id={}, clid={}, name={}",
                        info.id, info.client_id, info.name
                    ),
                });
                self.sync_streams_view();
            }
            StreamsEvent::Stopped(stopped) => {
                let stop_id = stopped.info.id;
                let roster_ready = self.self_channel_id != 0
                    && self.channel_roster_channel_id == self.self_channel_id;
                let was_peer_in_channel = Some(stopped.info.client_id) != self.self_client_id
                    && self.streams.contains_channel_stream(&stop_id);
                let watching_stopped = self
                    .streams
                    .session
                    .as_ref()
                    .and_then(|session| session.watch.as_ref())
                    .is_some_and(|watch| watch.stream_id == stop_id);
                if watching_stopped {
                    self.streams
                        .end_active_watch_best_effort(StreamEndReason::SourceStopped, &self.events);
                }
                let mut stopped_self_publish = false;
                if let Some(session) = self.streams.session.as_mut()
                    && session
                        .publish
                        .as_ref()
                        .is_some_and(|publish| publish.stream.id() == stop_id)
                {
                    session.publish = None;
                    stopped_self_publish = true;
                    tracing::info!(
                        target: "session",
                        stream_id = %stop_id,
                        cause = "server_terminated",
                        "screen share stopped"
                    );
                    self.emit(SessionEvent::ScreenShareStopped);
                }
                self.sync_streams_view();
                if stopped_self_publish || watching_stopped || (roster_ready && was_peer_in_channel)
                {
                    self.play_cue(SoundCueKind::StreamStop, false, false);
                }
            }
            StreamsEvent::ViewerJoined(_) => {}
            StreamsEvent::ViewerLeft(ev) => {
                if let Some(session) = self.streams.session.as_mut()
                    && let Some(publish) = session.publish.as_mut()
                    && publish.stream.id() == ev.info.id
                {
                    // 仅清理已进入终态/已关闭的旧会话，防止迟到的总线事件误删重连后的新观众。
                    let mut removed = false;
                    if publish.requests.get(&ev.client_id).is_some_and(|pending| {
                        !pending.responding
                            && matches!(
                                pending.request.state(),
                                JoinRequestState::Withdrawn | JoinRequestState::Ended
                            )
                    }) {
                        publish.requests.remove(&ev.client_id);
                        removed = true;
                    }
                    if publish
                        .viewers
                        .get(&ev.client_id)
                        .is_some_and(|accepted| accepted.peer.closed())
                    {
                        publish.viewers.remove(&ev.client_id);
                        removed = true;
                    }
                    if removed {
                        self.emit(SessionEvent::StreamViewerLeft {
                            stream_id: ev.info.id,
                            viewer_clid: ev.client_id,
                        });
                    }
                }
            }
            StreamsEvent::Error(err) => match err {
                StreamError::Unsupported(err) => {
                    let should_log = self.streams.session.as_mut().is_some_and(|session| {
                        let first = !session.unsupported_logged;
                        session.unsupported_logged = true;
                        first
                    });
                    if should_log {
                        tracing::info!(
                            target: "session",
                            code = "screen_share_unsupported",
                            server_family = %err.family,
                            server_version = %err.version,
                            "server does not support screen sharing"
                        );
                        self.emit(SessionEvent::Log {
                            level: "info".into(),
                            message: "server does not support TS6 screen sharing".into(),
                        });
                    }
                }
                StreamError::Aborted(_) => {}
                other => {
                    tracing::warn!(
                        target: "session",
                        code = "stream_bus_error",
                        error = %other,
                        "screen share bus error"
                    );
                    self.emit(SessionEvent::Log {
                        level: "warn".into(),
                        message: format!("screen share error: {other}"),
                    });
                }
            },
            StreamsEvent::Warning(warning) => {
                tracing::warn!(
                    target: "session",
                    code = "stream_bus_warning",
                    stream_id = %warning.stream_id,
                    warning = %warning.message,
                    "screen share bus warning"
                );
                self.emit(SessionEvent::Log {
                    level: "warn".into(),
                    message: format!(
                        "screen share warning [{}]: {}",
                        warning.stream_id, warning.message
                    ),
                });
            }
        }
    }
}
