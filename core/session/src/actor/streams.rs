//! Actor 与 `tsclient_rs::stream::Streams` 的桥接：`ActiveStreamSession` 持有观看与本地推流句柄。

use std::cell::RefCell;
use std::collections::HashMap;
use std::future::Future;
use std::pin::Pin;
use std::rc::Rc;
use std::sync::Arc;

use tokio::sync::watch;
use tokio::task::JoinHandle;
use tsclient_rs::AbortSignal;
use tsclient_rs::stream::{
    IceCandidate, JoinRequest, JoinRequestCloseCause, JoinRequestEvent, JoinRequestState,
    PeerEvent, PublishOptions, PublishedStream, PublishedStreamEvent, StreamError, StreamInfo,
    StreamSubscription, StreamTransport, Streams, StreamsEvent, StreamsOptions, ViewerPeer,
    WatchOptions,
};

use super::*;
use crate::streams::{
    PublisherSignal, StreamEndReason, ice_candidate, peer_close_reason, project_channel_streams,
    publish_options, stream_error, watch_error_reason,
};

struct PumpGuard(JoinHandle<()>);

impl Drop for PumpGuard {
    fn drop(&mut self) {
        self.0.abort();
    }
}

trait StreamEventSource<E> {
    fn recv(&mut self) -> Pin<Box<dyn Future<Output = Option<E>> + '_>>;
}

struct TsEventSource<E>(StreamSubscription<E>);

impl<E> StreamEventSource<E> for TsEventSource<E> {
    fn recv(&mut self) -> Pin<Box<dyn Future<Output = Option<E>> + '_>> {
        Box::pin(async move { self.0.recv().await })
    }
}

trait StreamSessionBackend: Send + Sync {
    fn supported(&self) -> bool;
    fn list(&self) -> Vec<StreamInfo>;
    fn get(&self, id: &str) -> Option<StreamInfo>;
    fn refresh_client(&self, client_id: u16);
    fn subscribe(&self) -> Box<dyn StreamEventSource<StreamsEvent>>;
    fn publish<'a>(
        &'a self,
        options: PublishOptions,
    ) -> Pin<Box<dyn Future<Output = Result<PublishedStreamHandle, StreamError>> + 'a>>;
    fn watch<'a>(
        &'a self,
        target: String,
        options: WatchOptions,
    ) -> Pin<Box<dyn Future<Output = Result<StreamViewHandle, StreamError>> + 'a>>;
    fn dispose(&self);
}

struct TsStreams(Streams);

impl StreamSessionBackend for TsStreams {
    fn supported(&self) -> bool {
        self.0.supported()
    }

    fn list(&self) -> Vec<StreamInfo> {
        self.0.list()
    }

    fn get(&self, id: &str) -> Option<StreamInfo> {
        self.0.get(id)
    }

    fn refresh_client(&self, client_id: u16) {
        self.0.refresh_client(client_id);
    }

    fn subscribe(&self) -> Box<dyn StreamEventSource<StreamsEvent>> {
        Box::new(TsEventSource(self.0.subscribe()))
    }

    fn publish<'a>(
        &'a self,
        options: PublishOptions,
    ) -> Pin<Box<dyn Future<Output = Result<PublishedStreamHandle, StreamError>> + 'a>> {
        Box::pin(async move {
            self.0
                .publish(options)
                .await
                .map(|stream| PublishedStreamHandle::new(Arc::new(TsPublishedStream(stream))))
        })
    }

    fn watch<'a>(
        &'a self,
        target: String,
        options: WatchOptions,
    ) -> Pin<Box<dyn Future<Output = Result<StreamViewHandle, StreamError>> + 'a>> {
        Box::pin(async move {
            self.0
                .watch(target.as_str(), options)
                .await
                .map(|view| StreamViewHandle::new(Arc::new(TsWatchedStream(view))))
        })
    }

    fn dispose(&self) {
        self.0.dispose();
    }
}

pub(crate) enum PublishedEvent {
    Request(JoinRequestHandle),
    Ended,
}

impl std::fmt::Debug for PublishedEvent {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            Self::Request(request) => f.debug_tuple("Request").field(request).finish(),
            Self::Ended => f.write_str("Ended"),
        }
    }
}

trait PublishedStreamBackend: Send + Sync {
    fn id(&self) -> &str;
    fn subscribe(&self) -> Box<dyn StreamEventSource<PublishedEvent>>;
    fn stop<'a>(
        &'a self,
        reason: u32,
    ) -> Pin<Box<dyn Future<Output = Result<(), StreamError>> + 'a>>;
}

struct TsPublishedStream(PublishedStream);

struct TsPublishedSubscription(StreamSubscription<PublishedStreamEvent>);

impl StreamEventSource<PublishedEvent> for TsPublishedSubscription {
    fn recv(&mut self) -> Pin<Box<dyn Future<Output = Option<PublishedEvent>> + '_>> {
        Box::pin(async move {
            match self.0.recv().await? {
                PublishedStreamEvent::Request(request) => Some(PublishedEvent::Request(
                    JoinRequestHandle::new(Arc::new(TsJoinRequest(request))),
                )),
                PublishedStreamEvent::Ended(_) => Some(PublishedEvent::Ended),
            }
        })
    }
}

impl PublishedStreamBackend for TsPublishedStream {
    fn id(&self) -> &str {
        self.0.id()
    }

    fn subscribe(&self) -> Box<dyn StreamEventSource<PublishedEvent>> {
        Box::new(TsPublishedSubscription(self.0.subscribe()))
    }

    fn stop<'a>(
        &'a self,
        reason: u32,
    ) -> Pin<Box<dyn Future<Output = Result<(), StreamError>> + 'a>> {
        Box::pin(async move { self.0.stop(reason).await })
    }
}

#[derive(Clone)]
pub(crate) struct PublishedStreamHandle(Arc<dyn PublishedStreamBackend>);

impl std::fmt::Debug for PublishedStreamHandle {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("PublishedStreamHandle")
            .field("id", &self.id())
            .finish()
    }
}

impl PublishedStreamHandle {
    fn new(backend: Arc<dyn PublishedStreamBackend>) -> Self {
        Self(backend)
    }

    fn id(&self) -> &str {
        self.0.id()
    }

    fn subscribe(&self) -> Box<dyn StreamEventSource<PublishedEvent>> {
        self.0.subscribe()
    }

    async fn stop(&self, reason: u32) -> Result<(), StreamError> {
        self.0.stop(reason).await
    }
}

trait ViewerPeerBackend: Send + Sync {
    fn stream_id(&self) -> &str;
    fn closed(&self) -> bool;
    fn subscribe(&self) -> Box<dyn StreamEventSource<PeerEvent>>;
    fn send_candidate<'a>(
        &'a self,
        candidate: &'a IceCandidate,
    ) -> Pin<Box<dyn Future<Output = Result<(), StreamError>> + 'a>>;
    fn close<'a>(&'a self) -> Pin<Box<dyn Future<Output = Result<(), StreamError>> + 'a>>;
    fn kick<'a>(
        &'a self,
        reason: u16,
    ) -> Pin<Box<dyn Future<Output = Result<(), StreamError>> + 'a>>;
}

struct TsViewerPeer(ViewerPeer);

impl ViewerPeerBackend for TsViewerPeer {
    fn stream_id(&self) -> &str {
        self.0.stream_id()
    }

    fn closed(&self) -> bool {
        self.0.closed()
    }

    fn subscribe(&self) -> Box<dyn StreamEventSource<PeerEvent>> {
        Box::new(TsEventSource(self.0.subscribe()))
    }

    fn send_candidate<'a>(
        &'a self,
        candidate: &'a IceCandidate,
    ) -> Pin<Box<dyn Future<Output = Result<(), StreamError>> + 'a>> {
        Box::pin(async move { self.0.send_candidate(candidate).await })
    }

    fn close<'a>(&'a self) -> Pin<Box<dyn Future<Output = Result<(), StreamError>> + 'a>> {
        Box::pin(async move { self.0.close().await })
    }

    fn kick<'a>(
        &'a self,
        reason: u16,
    ) -> Pin<Box<dyn Future<Output = Result<(), StreamError>> + 'a>> {
        Box::pin(async move { self.0.kick(reason).await })
    }
}

#[derive(Clone)]
pub(crate) struct ViewerPeerHandle(Arc<dyn ViewerPeerBackend>);

impl std::fmt::Debug for ViewerPeerHandle {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("ViewerPeerHandle")
            .field("stream_id", &self.stream_id())
            .field("closed", &self.closed())
            .finish()
    }
}

impl ViewerPeerHandle {
    fn new(backend: Arc<dyn ViewerPeerBackend>) -> Self {
        Self(backend)
    }

    fn stream_id(&self) -> &str {
        self.0.stream_id()
    }

    pub(crate) fn closed(&self) -> bool {
        self.0.closed()
    }

    fn subscribe(&self) -> Box<dyn StreamEventSource<PeerEvent>> {
        self.0.subscribe()
    }

    async fn send_candidate(&self, candidate: &IceCandidate) -> Result<(), StreamError> {
        self.0.send_candidate(candidate).await
    }

    async fn close(&self) -> Result<(), StreamError> {
        self.0.close().await
    }

    async fn kick(&self, reason: u16) -> Result<(), StreamError> {
        self.0.kick(reason).await
    }
}

trait JoinRequestBackend: Send + Sync {
    fn viewer_client_id(&self) -> i32;
    fn state(&self) -> JoinRequestState;
    fn subscribe(&self) -> Box<dyn StreamEventSource<JoinRequestEvent>>;
    fn accept<'a>(
        &'a self,
        offer: &'a str,
        message: &'a str,
    ) -> Pin<Box<dyn Future<Output = Result<ViewerPeerHandle, StreamError>> + 'a>>;
    fn deny<'a>(
        &'a self,
        reason: &'a str,
    ) -> Pin<Box<dyn Future<Output = Result<(), StreamError>> + 'a>>;
}

struct TsJoinRequest(JoinRequest);

impl JoinRequestBackend for TsJoinRequest {
    fn viewer_client_id(&self) -> i32 {
        self.0.viewer().client_id
    }

    fn state(&self) -> JoinRequestState {
        self.0.state()
    }

    fn subscribe(&self) -> Box<dyn StreamEventSource<JoinRequestEvent>> {
        Box::new(TsEventSource(self.0.subscribe()))
    }

    fn accept<'a>(
        &'a self,
        offer: &'a str,
        message: &'a str,
    ) -> Pin<Box<dyn Future<Output = Result<ViewerPeerHandle, StreamError>> + 'a>> {
        Box::pin(async move {
            self.0
                .accept(offer, message)
                .await
                .map(|peer| ViewerPeerHandle::new(Arc::new(TsViewerPeer(peer))))
        })
    }

    fn deny<'a>(
        &'a self,
        reason: &'a str,
    ) -> Pin<Box<dyn Future<Output = Result<(), StreamError>> + 'a>> {
        Box::pin(async move { self.0.deny(reason).await })
    }
}

#[derive(Clone)]
pub(crate) struct JoinRequestHandle(Arc<dyn JoinRequestBackend>);

impl std::fmt::Debug for JoinRequestHandle {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("JoinRequestHandle")
            .field("viewer_client_id", &self.viewer_client_id())
            .field("state", &self.state())
            .finish()
    }
}

impl JoinRequestHandle {
    fn new(backend: Arc<dyn JoinRequestBackend>) -> Self {
        Self(backend)
    }

    fn viewer_client_id(&self) -> i32 {
        self.0.viewer_client_id()
    }

    fn state(&self) -> JoinRequestState {
        self.0.state()
    }

    fn subscribe(&self) -> Box<dyn StreamEventSource<JoinRequestEvent>> {
        self.0.subscribe()
    }

    async fn accept(&self, offer: &str, message: &str) -> Result<ViewerPeerHandle, StreamError> {
        self.0.accept(offer, message).await
    }

    async fn deny(&self, reason: &str) -> Result<(), StreamError> {
        self.0.deny(reason).await
    }
}

trait WatchedStreamBackend: Send + Sync {
    fn stream_id(&self) -> &str;
    fn client_id(&self) -> i32;
    fn offer(&self) -> &str;
    fn closed(&self) -> bool;
    fn subscribe(&self) -> Box<dyn StreamEventSource<PeerEvent>>;
    fn answer<'a>(
        &'a self,
        sdp: &'a str,
    ) -> Pin<Box<dyn Future<Output = Result<(), StreamError>> + 'a>>;
    fn send_candidate<'a>(
        &'a self,
        candidate: &'a IceCandidate,
    ) -> Pin<Box<dyn Future<Output = Result<(), StreamError>> + 'a>>;
    fn leave<'a>(&'a self) -> Pin<Box<dyn Future<Output = Result<(), StreamError>> + 'a>>;
}

struct TsWatchedStream(tsclient_rs::stream::StreamView);

impl WatchedStreamBackend for TsWatchedStream {
    fn stream_id(&self) -> &str {
        self.0.stream_id()
    }

    fn client_id(&self) -> i32 {
        self.0.client_id()
    }

    fn offer(&self) -> &str {
        self.0.offer()
    }

    fn closed(&self) -> bool {
        self.0.closed()
    }

    fn subscribe(&self) -> Box<dyn StreamEventSource<PeerEvent>> {
        Box::new(TsEventSource(self.0.subscribe()))
    }

    fn answer<'a>(
        &'a self,
        sdp: &'a str,
    ) -> Pin<Box<dyn Future<Output = Result<(), StreamError>> + 'a>> {
        Box::pin(async move { self.0.answer(sdp).await })
    }

    fn send_candidate<'a>(
        &'a self,
        candidate: &'a IceCandidate,
    ) -> Pin<Box<dyn Future<Output = Result<(), StreamError>> + 'a>> {
        Box::pin(async move { self.0.send_candidate(candidate).await })
    }

    fn leave<'a>(&'a self) -> Pin<Box<dyn Future<Output = Result<(), StreamError>> + 'a>> {
        Box::pin(async move { self.0.leave().await })
    }
}

#[derive(Clone)]
pub(crate) struct StreamViewHandle(Arc<dyn WatchedStreamBackend>);

impl std::fmt::Debug for StreamViewHandle {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("StreamViewHandle")
            .field("stream_id", &self.stream_id())
            .field("client_id", &self.client_id())
            .finish()
    }
}

impl StreamViewHandle {
    fn new(backend: Arc<dyn WatchedStreamBackend>) -> Self {
        Self(backend)
    }

    fn stream_id(&self) -> &str {
        self.0.stream_id()
    }

    fn client_id(&self) -> i32 {
        self.0.client_id()
    }

    fn offer(&self) -> &str {
        self.0.offer()
    }

    pub(crate) fn closed(&self) -> bool {
        self.0.closed()
    }

    fn subscribe(&self) -> Box<dyn StreamEventSource<PeerEvent>> {
        self.0.subscribe()
    }

    async fn answer(&self, sdp: &str) -> Result<(), StreamError> {
        self.0.answer(sdp).await
    }

    async fn send_candidate(&self, candidate: &IceCandidate) -> Result<(), StreamError> {
        self.0.send_candidate(candidate).await
    }

    pub(crate) async fn leave(&self) -> Result<(), StreamError> {
        self.0.leave().await
    }
}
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

    fn refresh_client(&self, clid: u16) {
        self.streams.refresh_client(clid);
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

/// 命令失败回送前先落盘 WARN，携带操作名与关联流 id。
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
                    .and_then(|client| client.client(clid))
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
        }
        if self.self_channel_id != 0
            && channel_id == self.self_channel_id
            && Some(peer_clid) != self.self_client_id
            && let Ok(clid) = u16::try_from(peer_clid)
            && clid != 0
            && let Some(session) = self.streams.session.as_ref()
            && !session
                .infos()
                .iter()
                .any(|info| info.client_id == peer_clid)
        {
            session.refresh_client(clid);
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

    pub(super) fn join_stream(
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
        let Some(info) = session.get_info(&stream_id) else {
            if !session.streams.supported() {
                return Err(SessionError::Stream(
                    "server does not support TS6 screen sharing".into(),
                ));
            }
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
                    outcome: Err(StreamError::Aborted),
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
                    outcome: Err(StreamError::Aborted),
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
    pub(super) fn leave_stream(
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
                    session.record_watch_cleanup(&watch.stream_id, closed_rx);
                    self.sync_streams_view();
                    self.emit(SessionEvent::StreamEnded {
                        stream_id: watch.stream_id,
                        reason: StreamEndReason::Left,
                    });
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
                let mut wait_done = done.clone();
                session.record_watch_cleanup(&watch.stream_id, done);
                self.sync_streams_view();
                self.emit(SessionEvent::StreamEnded {
                    stream_id: watch.stream_id,
                    reason: StreamEndReason::Left,
                });
                tokio::task::spawn_local(async move {
                    let _ = wait_done.wait_for(|&finished| finished).await;
                    let _ = signals.send(SessionSignal::StreamCommandFinished {
                        epoch,
                        stream_epoch,
                        require_matching_epoch: false,
                        outcome: Ok(()),
                        reply,
                    });
                });
            }
            WatchPhase::Active { view, _task } => {
                drop(_task);
                let (closed_tx, closed_rx) = watch::channel(false);
                session.record_watch_cleanup(&watch.stream_id, closed_rx);
                self.sync_streams_view();
                self.emit(SessionEvent::StreamEnded {
                    stream_id: watch.stream_id,
                    reason: StreamEndReason::Left,
                });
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
                    let _ = signals.send(SessionSignal::StreamCommandFinished {
                        epoch,
                        stream_epoch,
                        require_matching_epoch: false,
                        outcome,
                        reply,
                    });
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

    pub(super) fn send_stream_answer(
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
            let _ = signals.send(SessionSignal::StreamCommandFinished {
                epoch,
                stream_epoch,
                require_matching_epoch: true,
                outcome,
                reply,
            });
        });
    }

    pub(super) fn send_stream_ice_candidate(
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
            let _ = signals.send(SessionSignal::StreamCommandFinished {
                epoch,
                stream_epoch,
                require_matching_epoch: true,
                outcome,
                reply,
            });
        });
    }

    pub(super) fn start_screen_share(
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

    pub(super) fn handle_start_screen_share_resolved(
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
                let _ = reply.send(Ok(()));
            }
            Err(err) => {
                reply_stream_err("start_screen_share", "", reply, stream_error(err));
            }
        }
    }

    pub(super) fn stop_screen_share(&mut self, reply: oneshot::Sender<Result<(), SessionError>>) {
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

    pub(super) fn respond_stream_join_request(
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

    pub(super) fn handle_stream_join_response_resolved(&mut self, response: StreamJoinResponse) {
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

    pub(super) fn send_publisher_ice_candidate(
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

    pub(super) fn kick_stream_viewer(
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

    pub(super) fn handle_stream_command_finished(
        &self,
        epoch: u64,
        stream_epoch: u64,
        require_matching_epoch: bool,
        outcome: Result<(), StreamError>,
        reply: oneshot::Sender<Result<(), SessionError>>,
    ) {
        if epoch != self.connection_epoch {
            reply_stream_err("stream_command", "", reply, SessionError::NotConnected);
            return;
        }
        if require_matching_epoch && !self.streams.matches_epoch(stream_epoch) {
            let err = match outcome {
                Err(err) => stream_error(err),
                Ok(()) => SessionError::Stream("screen share session has ended".into()),
            };
            reply_stream_err("stream_command", "", reply, err);
            return;
        }
        match outcome.map_err(stream_error) {
            Ok(()) => {
                let _ = reply.send(Ok(()));
            }
            Err(err) => reply_stream_err("stream_command", "", reply, err),
        }
    }

    pub(super) fn handle_streams_bus_event(&mut self, event: StreamsEvent) {
        match event {
            StreamsEvent::Started(info) | StreamsEvent::Updated(info) => {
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
                if let Some(session) = self.streams.session.as_mut()
                    && session
                        .publish
                        .as_ref()
                        .is_some_and(|publish| publish.stream.id() == stop_id)
                {
                    session.publish = None;
                    tracing::info!(
                        target: "session",
                        stream_id = %stop_id,
                        cause = "server_terminated",
                        "screen share stopped"
                    );
                    self.emit(SessionEvent::ScreenShareStopped);
                }
                self.sync_streams_view();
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
                StreamError::Unsupported(_) => {
                    let should_log = self.streams.session.as_mut().is_some_and(|session| {
                        let first = !session.unsupported_logged;
                        session.unsupported_logged = true;
                        first
                    });
                    if should_log {
                        self.emit(SessionEvent::Log {
                            level: "info".into(),
                            message: "server does not support TS6 screen sharing".into(),
                        });
                    }
                }
                StreamError::Aborted => {}
                other => {
                    self.emit(SessionEvent::Log {
                        level: "warn".into(),
                        message: format!("screen share error: {other}"),
                    });
                }
            },
            StreamsEvent::Warning(warning) => {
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

    pub(super) fn handle_watch_resolved(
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
                if let Some(session) = self.streams.session.as_mut()
                    && let Some(watch) = session.watch.as_mut()
                    && watch.id == watch_id
                {
                    watch.phase = WatchPhase::Active {
                        view,
                        _task: PumpGuard(peer_task),
                    };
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
                if !matches!(err, StreamError::Aborted) {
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

    pub(super) fn handle_viewer_peer_event(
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
            }
            PeerEvent::Answer(_) | PeerEvent::Signal(_) => {}
        }
    }

    pub(super) fn handle_published_stream_event(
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

    pub(super) fn handle_join_request_closed(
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

    pub(super) fn handle_publisher_peer_event(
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

#[cfg(test)]
mod tests {
    use super::*;
    use crate::actor::test_support::*;
    use std::sync::Mutex;
    use std::sync::atomic::{AtomicBool, AtomicUsize, Ordering};
    use tsclient_rs::stream::{
        StreamAccessibility, StreamEndCause, StreamSource, StreamStoppedEvent, StreamViewerEvent,
        StreamsUnsupportedError,
    };
    use tsclient_rs::{ClientInfo, ClientOptions};

    async fn run_local<F: Future>(fut: F) -> F::Output {
        tokio::task::LocalSet::new().run_until(fut).await
    }

    fn make_client() -> Arc<Client> {
        Arc::new(Client::new(
            tsclient_rs::generateIdentity(0),
            "127.0.0.1:9987".into(),
            "Self".into(),
            ClientOptions::default(),
        ))
    }

    fn stream_info(id: &str, client_id: i32, name: &str) -> StreamInfo {
        StreamInfo {
            id: id.to_string(),
            client_id,
            name: name.to_string(),
            source: Some(StreamSource::Window),
            audio: true,
            bitrate: Some(2_500_000),
            accessibility: Some(StreamAccessibility::Public),
            transport: None,
            viewer_limit: Some(0),
            viewers: None,
        }
    }

    struct ChannelSource<E> {
        rx: mpsc::UnboundedReceiver<E>,
    }

    impl<E> StreamEventSource<E> for ChannelSource<E> {
        fn recv(&mut self) -> Pin<Box<dyn Future<Output = Option<E>> + '_>> {
            Box::pin(async move { self.rx.recv().await })
        }
    }

    struct FakeStreamViewShared {
        closed: AtomicBool,
        answers: Mutex<Vec<String>>,
        candidates: Mutex<Vec<IceCandidate>>,
        leave_calls: AtomicUsize,
    }

    #[derive(Clone)]
    struct FakeStreamViewControl {
        shared: Arc<FakeStreamViewShared>,
        tx: mpsc::UnboundedSender<PeerEvent>,
    }

    impl FakeStreamViewControl {
        fn emit(&self, event: PeerEvent) {
            let _ = self.tx.send(event);
        }

        fn answers(&self) -> Vec<String> {
            self.shared.answers.lock().unwrap().clone()
        }

        fn candidates(&self) -> Vec<IceCandidate> {
            self.shared.candidates.lock().unwrap().clone()
        }

        fn leave_calls(&self) -> usize {
            self.shared.leave_calls.load(Ordering::Acquire)
        }
    }

    struct FakeWatchedStream {
        stream_id: String,
        client_id: i32,
        offer: String,
        shared: Arc<FakeStreamViewShared>,
        rx: Mutex<Option<mpsc::UnboundedReceiver<PeerEvent>>>,
    }

    impl WatchedStreamBackend for FakeWatchedStream {
        fn stream_id(&self) -> &str {
            &self.stream_id
        }

        fn client_id(&self) -> i32 {
            self.client_id
        }

        fn offer(&self) -> &str {
            &self.offer
        }

        fn closed(&self) -> bool {
            self.shared.closed.load(Ordering::Acquire)
        }

        fn subscribe(&self) -> Box<dyn StreamEventSource<PeerEvent>> {
            let rx = self
                .rx
                .lock()
                .unwrap()
                .take()
                .expect("stream already subscribed");
            Box::new(ChannelSource { rx })
        }

        fn answer<'a>(
            &'a self,
            sdp: &'a str,
        ) -> Pin<Box<dyn Future<Output = Result<(), StreamError>> + 'a>> {
            let sdp = sdp.to_string();
            let shared = Arc::clone(&self.shared);
            Box::pin(async move {
                shared.answers.lock().unwrap().push(sdp);
                Ok(())
            })
        }

        fn send_candidate<'a>(
            &'a self,
            candidate: &'a IceCandidate,
        ) -> Pin<Box<dyn Future<Output = Result<(), StreamError>> + 'a>> {
            let candidate = candidate.clone();
            let shared = Arc::clone(&self.shared);
            Box::pin(async move {
                shared.candidates.lock().unwrap().push(candidate);
                Ok(())
            })
        }

        fn leave<'a>(&'a self) -> Pin<Box<dyn Future<Output = Result<(), StreamError>> + 'a>> {
            let shared = Arc::clone(&self.shared);
            Box::pin(async move {
                shared.leave_calls.fetch_add(1, Ordering::AcqRel);
                shared.closed.store(true, Ordering::Release);
                Ok(())
            })
        }
    }

    fn fake_watched_stream(
        id: &str,
        client_id: i32,
        offer: &str,
    ) -> (StreamViewHandle, FakeStreamViewControl) {
        let (tx, rx) = mpsc::unbounded_channel();
        let shared = Arc::new(FakeStreamViewShared {
            closed: AtomicBool::new(false),
            answers: Mutex::new(Vec::new()),
            candidates: Mutex::new(Vec::new()),
            leave_calls: AtomicUsize::new(0),
        });
        let backend = FakeWatchedStream {
            stream_id: id.to_string(),
            client_id,
            offer: offer.to_string(),
            shared: Arc::clone(&shared),
            rx: Mutex::new(Some(rx)),
        };
        (
            StreamViewHandle::new(Arc::new(backend)),
            FakeStreamViewControl { shared, tx },
        )
    }

    struct FakeViewerPeerShared {
        closed: AtomicBool,
        candidates: Mutex<Vec<IceCandidate>>,
        send_error: Mutex<Option<StreamError>>,
        kicks: Mutex<Vec<u16>>,
    }

    #[derive(Clone)]
    struct FakeViewerPeerControl {
        shared: Arc<FakeViewerPeerShared>,
        tx: mpsc::UnboundedSender<PeerEvent>,
    }

    impl FakeViewerPeerControl {
        fn emit(&self, event: PeerEvent) {
            let _ = self.tx.send(event);
        }

        fn closed(&self) -> bool {
            self.shared.closed.load(Ordering::Acquire)
        }

        fn candidates(&self) -> Vec<IceCandidate> {
            self.shared.candidates.lock().unwrap().clone()
        }

        fn set_send_error(&self, error: Option<StreamError>) {
            *self.shared.send_error.lock().unwrap() = error;
        }

        fn kicks(&self) -> Vec<u16> {
            self.shared.kicks.lock().unwrap().clone()
        }
    }

    struct FakeViewerPeerBackend {
        stream_id: String,
        shared: Arc<FakeViewerPeerShared>,
        rx: Mutex<Option<mpsc::UnboundedReceiver<PeerEvent>>>,
    }

    impl ViewerPeerBackend for FakeViewerPeerBackend {
        fn stream_id(&self) -> &str {
            &self.stream_id
        }

        fn closed(&self) -> bool {
            self.shared.closed.load(Ordering::Acquire)
        }

        fn subscribe(&self) -> Box<dyn StreamEventSource<PeerEvent>> {
            let rx = self
                .rx
                .lock()
                .unwrap()
                .take()
                .expect("peer already subscribed");
            Box::new(ChannelSource { rx })
        }

        fn send_candidate<'a>(
            &'a self,
            candidate: &'a IceCandidate,
        ) -> Pin<Box<dyn Future<Output = Result<(), StreamError>> + 'a>> {
            let candidate = candidate.clone();
            let shared = Arc::clone(&self.shared);
            Box::pin(async move {
                if let Some(err) = shared.send_error.lock().unwrap().clone() {
                    return Err(err);
                }
                shared.candidates.lock().unwrap().push(candidate);
                Ok(())
            })
        }

        fn close<'a>(&'a self) -> Pin<Box<dyn Future<Output = Result<(), StreamError>> + 'a>> {
            let shared = Arc::clone(&self.shared);
            Box::pin(async move {
                shared.closed.store(true, Ordering::Release);
                Ok(())
            })
        }

        fn kick<'a>(
            &'a self,
            reason: u16,
        ) -> Pin<Box<dyn Future<Output = Result<(), StreamError>> + 'a>> {
            let shared = Arc::clone(&self.shared);
            Box::pin(async move {
                shared.kicks.lock().unwrap().push(reason);
                shared.closed.store(true, Ordering::Release);
                Ok(())
            })
        }
    }

    fn fake_viewer_peer(stream_id: &str) -> (ViewerPeerHandle, FakeViewerPeerControl) {
        let (tx, rx) = mpsc::unbounded_channel();
        let shared = Arc::new(FakeViewerPeerShared {
            closed: AtomicBool::new(false),
            candidates: Mutex::new(Vec::new()),
            send_error: Mutex::new(None),
            kicks: Mutex::new(Vec::new()),
        });
        let backend = FakeViewerPeerBackend {
            stream_id: stream_id.to_string(),
            shared: Arc::clone(&shared),
            rx: Mutex::new(Some(rx)),
        };
        (
            ViewerPeerHandle::new(Arc::new(backend)),
            FakeViewerPeerControl { shared, tx },
        )
    }

    #[derive(Clone)]
    struct FakeJoinRequestControl {
        state: Arc<Mutex<JoinRequestState>>,
        offers_seen: Arc<Mutex<Vec<String>>>,
        tx: mpsc::UnboundedSender<JoinRequestEvent>,
    }

    impl FakeJoinRequestControl {
        fn state(&self) -> JoinRequestState {
            *self.state.lock().unwrap()
        }

        fn offers_seen(&self) -> Vec<String> {
            self.offers_seen.lock().unwrap().clone()
        }

        fn close(&self, cause: JoinRequestCloseCause) {
            let _ = self.tx.send(JoinRequestEvent::Closed { cause });
        }
    }

    struct FakeJoinRequestBackend {
        viewer_clid: i32,
        state: Arc<Mutex<JoinRequestState>>,
        offers_seen: Arc<Mutex<Vec<String>>>,
        accept_result: Mutex<Option<Result<ViewerPeerHandle, StreamError>>>,
        deny_result: Mutex<Option<Result<(), StreamError>>>,
        rx: Mutex<Option<mpsc::UnboundedReceiver<JoinRequestEvent>>>,
    }

    impl JoinRequestBackend for FakeJoinRequestBackend {
        fn viewer_client_id(&self) -> i32 {
            self.viewer_clid
        }

        fn state(&self) -> JoinRequestState {
            *self.state.lock().unwrap()
        }

        fn subscribe(&self) -> Box<dyn StreamEventSource<JoinRequestEvent>> {
            let rx = self
                .rx
                .lock()
                .unwrap()
                .take()
                .expect("request already subscribed");
            Box::new(ChannelSource { rx })
        }

        fn accept<'a>(
            &'a self,
            offer: &'a str,
            _message: &'a str,
        ) -> Pin<Box<dyn Future<Output = Result<ViewerPeerHandle, StreamError>> + 'a>> {
            let offer = offer.to_string();
            Box::pin(async move {
                self.offers_seen.lock().unwrap().push(offer);
                let result = self
                    .accept_result
                    .lock()
                    .unwrap()
                    .take()
                    .expect("missing fake accept_result");
                match result {
                    Ok(peer) => {
                        *self.state.lock().unwrap() = JoinRequestState::Accepted;
                        Ok(peer)
                    }
                    Err(err) => {
                        *self.state.lock().unwrap() = JoinRequestState::Failed;
                        Err(err)
                    }
                }
            })
        }

        fn deny<'a>(
            &'a self,
            _reason: &'a str,
        ) -> Pin<Box<dyn Future<Output = Result<(), StreamError>> + 'a>> {
            Box::pin(async move {
                let result = self.deny_result.lock().unwrap().take().unwrap_or(Ok(()));
                if result.is_ok() {
                    *self.state.lock().unwrap() = JoinRequestState::Denied;
                }
                result
            })
        }
    }

    fn fake_join_request(
        viewer_clid: i32,
        accept_result: Result<ViewerPeerHandle, StreamError>,
    ) -> (JoinRequestHandle, FakeJoinRequestControl) {
        let (tx, rx) = mpsc::unbounded_channel();
        let state = Arc::new(Mutex::new(JoinRequestState::Pending));
        let offers_seen = Arc::new(Mutex::new(Vec::new()));
        let backend = FakeJoinRequestBackend {
            viewer_clid,
            state: Arc::clone(&state),
            offers_seen: Arc::clone(&offers_seen),
            accept_result: Mutex::new(Some(accept_result)),
            deny_result: Mutex::new(Some(Ok(()))),
            rx: Mutex::new(Some(rx)),
        };
        (
            JoinRequestHandle::new(Arc::new(backend)),
            FakeJoinRequestControl {
                state,
                offers_seen,
                tx,
            },
        )
    }

    struct FakePublishedShared {
        stop_reasons: Mutex<Vec<u32>>,
    }

    #[derive(Clone)]
    struct FakePublishedControl {
        id: String,
        shared: Arc<FakePublishedShared>,
        tx: mpsc::UnboundedSender<PublishedEvent>,
    }

    impl FakePublishedControl {
        fn emit_request(&self, request: JoinRequestHandle) {
            let _ = self.tx.send(PublishedEvent::Request(request));
        }

        fn stop_reasons(&self) -> Vec<u32> {
            self.shared.stop_reasons.lock().unwrap().clone()
        }
    }

    struct FakePublishedBackend {
        id: String,
        shared: Arc<FakePublishedShared>,
        rx: Mutex<Option<mpsc::UnboundedReceiver<PublishedEvent>>>,
    }

    impl PublishedStreamBackend for FakePublishedBackend {
        fn id(&self) -> &str {
            &self.id
        }

        fn subscribe(&self) -> Box<dyn StreamEventSource<PublishedEvent>> {
            let rx = self
                .rx
                .lock()
                .unwrap()
                .take()
                .expect("published already subscribed");
            Box::new(ChannelSource { rx })
        }

        fn stop<'a>(
            &'a self,
            reason: u32,
        ) -> Pin<Box<dyn Future<Output = Result<(), StreamError>> + 'a>> {
            Box::pin(async move {
                self.shared.stop_reasons.lock().unwrap().push(reason);
                Ok(())
            })
        }
    }

    fn fake_published_stream(id: &str) -> (PublishedStreamHandle, FakePublishedControl) {
        let (tx, rx) = mpsc::unbounded_channel();
        let shared = Arc::new(FakePublishedShared {
            stop_reasons: Mutex::new(Vec::new()),
        });
        let backend = FakePublishedBackend {
            id: id.to_string(),
            shared: Arc::clone(&shared),
            rx: Mutex::new(Some(rx)),
        };
        (
            PublishedStreamHandle::new(Arc::new(backend)),
            FakePublishedControl {
                id: id.to_string(),
                shared,
                tx,
            },
        )
    }

    type WatchHook = Box<
        dyn FnMut(
                String,
                WatchOptions,
            )
                -> Pin<Box<dyn Future<Output = Result<StreamViewHandle, StreamError>>>>
            + Send
            + Sync,
    >;

    struct FakeStreamsState {
        supported: bool,
        infos: std::collections::BTreeMap<String, StreamInfo>,
        bus_tx: Option<mpsc::UnboundedSender<StreamsEvent>>,
        refreshed: Vec<u16>,
        watch_calls: Vec<String>,
        watch_hook: Option<WatchHook>,
        publish_pending: bool,
        publish_options: Vec<PublishOptions>,
        published: Vec<FakePublishedControl>,
        next_publish_id: u64,
        disposed: bool,
    }

    #[derive(Clone)]
    struct FakeStreams {
        state: Arc<Mutex<FakeStreamsState>>,
    }

    impl FakeStreams {
        fn new() -> Self {
            Self {
                state: Arc::new(Mutex::new(FakeStreamsState {
                    supported: true,
                    infos: std::collections::BTreeMap::new(),
                    bus_tx: None,
                    refreshed: Vec::new(),
                    watch_calls: Vec::new(),
                    watch_hook: None,
                    publish_pending: false,
                    publish_options: Vec::new(),
                    published: Vec::new(),
                    next_publish_id: 1,
                    disposed: false,
                })),
            }
        }

        fn install(&self, actor: &mut Actor) {
            actor.install_stream_session(Arc::new(self.clone()));
        }

        fn set_supported(&self, supported: bool) {
            self.state.lock().unwrap().supported = supported;
        }

        fn set_watch_hook(&self, hook: WatchHook) {
            self.state.lock().unwrap().watch_hook = Some(hook);
        }

        fn set_publish_pending(&self, pending: bool) {
            self.state.lock().unwrap().publish_pending = pending;
        }

        fn emit_stream_event(&self, event: StreamsEvent) {
            let tx = {
                let mut state = self.state.lock().unwrap();
                match &event {
                    StreamsEvent::Started(info) | StreamsEvent::Updated(info) => {
                        state.infos.insert(info.id.clone(), info.clone());
                    }
                    StreamsEvent::Stopped(stopped) => {
                        state.infos.remove(&stopped.info.id);
                    }
                    _ => {}
                }
                state.bus_tx.clone()
            };
            if let Some(tx) = tx {
                let _ = tx.send(event);
            }
        }

        fn emit_started(&self, info: StreamInfo) {
            self.emit_stream_event(StreamsEvent::Started(info));
        }

        fn refreshed(&self) -> Vec<u16> {
            self.state.lock().unwrap().refreshed.clone()
        }

        fn publish_options(&self) -> Vec<PublishOptions> {
            self.state.lock().unwrap().publish_options.clone()
        }

        fn last_published(&self) -> FakePublishedControl {
            self.state
                .lock()
                .unwrap()
                .published
                .last()
                .cloned()
                .expect("no published stream recorded")
        }

        fn published_count(&self) -> usize {
            self.state.lock().unwrap().published.len()
        }

        fn is_disposed(&self) -> bool {
            self.state.lock().unwrap().disposed
        }
    }

    impl StreamSessionBackend for FakeStreams {
        fn supported(&self) -> bool {
            self.state.lock().unwrap().supported
        }

        fn list(&self) -> Vec<StreamInfo> {
            self.state.lock().unwrap().infos.values().cloned().collect()
        }

        fn get(&self, id: &str) -> Option<StreamInfo> {
            self.state.lock().unwrap().infos.get(id).cloned()
        }

        fn refresh_client(&self, client_id: u16) {
            self.state.lock().unwrap().refreshed.push(client_id);
        }

        fn subscribe(&self) -> Box<dyn StreamEventSource<StreamsEvent>> {
            let (tx, rx) = mpsc::unbounded_channel();
            self.state.lock().unwrap().bus_tx = Some(tx);
            Box::new(ChannelSource { rx })
        }

        fn publish<'a>(
            &'a self,
            options: PublishOptions,
        ) -> Pin<Box<dyn Future<Output = Result<PublishedStreamHandle, StreamError>> + 'a>>
        {
            let pending = {
                let mut state = self.state.lock().unwrap();
                let pending = state.publish_pending;
                state.publish_options.push(options.clone());
                if pending {
                    true
                } else {
                    let id = format!("pub-{}", state.next_publish_id);
                    state.next_publish_id += 1;
                    let (handle, control) = fake_published_stream(&id);
                    state.published.push(control);
                    return Box::pin(async move { Ok(handle) });
                }
            };
            if pending {
                let abort = options.abort;
                Box::pin(async move {
                    if let Some(abort) = abort {
                        abort.wait_for_abort().await;
                    } else {
                        std::future::pending::<()>().await;
                    }
                    Err(StreamError::Aborted)
                })
            } else {
                unreachable!()
            }
        }

        fn watch<'a>(
            &'a self,
            target: String,
            options: WatchOptions,
        ) -> Pin<Box<dyn Future<Output = Result<StreamViewHandle, StreamError>> + 'a>> {
            let abort = options.abort.clone();
            let mut state = self.state.lock().unwrap();
            state.watch_calls.push(target.clone());
            if let Some(hook) = state.watch_hook.as_mut() {
                hook(target, options)
            } else {
                Box::pin(async move {
                    if let Some(abort) = abort {
                        abort.wait_for_abort().await;
                    } else {
                        std::future::pending::<()>().await;
                    }
                    Err(StreamError::Aborted)
                })
            }
        }

        fn dispose(&self) {
            self.state.lock().unwrap().disposed = true;
        }
    }

    fn actor_with_streams(streams: &FakeStreams) -> Actor {
        let mut actor = audio_actor();
        let client = make_client();
        client.mark_connected();
        actor.client = Some(Arc::clone(&client));
        actor.self_client_id = Some(1);
        actor.self_channel_id = 5;
        streams.install(&mut actor);
        actor
    }

    async fn pump_actor_signals(actor: &mut Actor) {
        for _ in 0..8 {
            tokio::task::yield_now().await;
            while let Ok(sig) = actor.signal_rx.try_recv() {
                actor.handle_signal(sig).await;
            }
        }
    }

    fn drain_stream_events(
        rx: &mut broadcast::Receiver<SessionEvent>,
    ) -> Vec<(Vec<StreamView>, Option<String>)> {
        let mut out = Vec::new();
        while let Ok(event) = rx.try_recv() {
            if let SessionEvent::Streams { streams, watching } = event {
                out.push((streams, watching));
            }
        }
        out
    }

    fn drain_all_events(rx: &mut broadcast::Receiver<SessionEvent>) -> Vec<SessionEvent> {
        std::iter::from_fn(|| rx.try_recv().ok()).collect()
    }

    async fn join_stream_command(
        actor: &mut Actor,
        stream_id: &str,
        source_clid: i32,
    ) -> Result<(), SessionError> {
        let (tx, rx) = oneshot::channel();
        actor
            .handle(SessionCommand::JoinStream {
                stream_id: stream_id.into(),
                source_clid,
                reply: tx,
            })
            .await;
        rx.await.expect("join reply")
    }

    async fn respond_join_command(
        actor: &mut Actor,
        viewer_clid: i32,
        accept: bool,
        offer_sdp: &str,
    ) -> Result<(), SessionError> {
        let (tx, rx) = oneshot::channel();
        actor
            .handle(SessionCommand::RespondStreamJoinRequest {
                viewer_clid,
                accept,
                offer_sdp: offer_sdp.into(),
                reply: tx,
            })
            .await;
        pump_actor_signals(actor).await;
        rx.await.expect("join response reply")
    }

    async fn start_share_command(
        actor: &mut Actor,
        name: &str,
        viewer_limit: u32,
    ) -> Result<(), SessionError> {
        let (tx, rx) = oneshot::channel();
        actor
            .handle(SessionCommand::StartScreenShare {
                name: name.into(),
                audio: true,
                bitrate: 2_500_000,
                viewer_limit,
                reply: tx,
            })
            .await;
        pump_actor_signals(actor).await;
        rx.await.expect("start share reply")
    }

    async fn stop_share_command(actor: &mut Actor) -> Result<(), SessionError> {
        let (tx, rx) = oneshot::channel();
        actor
            .handle(SessionCommand::StopScreenShare { reply: tx })
            .await;
        pump_actor_signals(actor).await;
        rx.await.expect("stop share reply")
    }

    async fn publisher_ice_command(
        actor: &mut Actor,
        viewer_clid: i32,
        sdp: &str,
        mid: Option<&str>,
        m_line: Option<i32>,
    ) -> Result<(), SessionError> {
        let (tx, rx) = oneshot::channel();
        actor
            .handle(SessionCommand::SendPublisherIceCandidate {
                viewer_clid,
                sdp: sdp.into(),
                mid: mid.map(str::to_string),
                m_line,
                reply: tx,
            })
            .await;
        pump_actor_signals(actor).await;
        rx.await.expect("publisher ice reply")
    }

    async fn set_power_mode_command(actor: &mut Actor, mode: PowerMode) {
        let (tx, rx) = oneshot::channel();
        actor
            .handle(SessionCommand::SetPowerMode { mode, reply: tx })
            .await;
        rx.await.expect("power mode reply").expect("power mode ok");
    }

    #[tokio::test]
    async fn pre_join_streamer_visible_when_snapshot_arrives_after_500ms_early_stream_first() {
        run_local(async {
            let streams = FakeStreams::new();
            let mut actor = actor_with_streams(&streams);

            actor.commit_snapshot(
                vec![],
                vec![ClientView::from(client_info(1, 5, "Self"))],
                true,
            );
            let mut events = actor.events.subscribe();

            // 此时对方已在开播，Streams 在频道映射尚未到达前即缓存该流（不得丢弃）。
            streams.emit_started(stream_info("s1", 2, "Screen"));
            pump_actor_signals(&mut actor).await;
            assert!(drain_stream_events(&mut events).is_empty());

            // 晚于 500ms 才到齐的目录快照补齐了开播者频道与标志。
            actor.handle_view_snapshot(
                Vec::new(),
                vec![
                    client_info(1, 0, "Self"),
                    ClientInfo {
                        is_streaming: Some(true),
                        ..client_info(2, 5, "Streamer")
                    },
                ],
            );
            pump_actor_signals(&mut actor).await;

            let mut saw_snapshot_flag = false;
            let mut stream_updates = Vec::new();
            while let Ok(event) = events.try_recv() {
                match event {
                    SessionEvent::Snapshot { clients, .. } => {
                        let peer = clients.iter().find(|c| c.id == 2).expect("peer row");
                        assert!(peer.is_streaming);
                        saw_snapshot_flag = true;
                    }
                    SessionEvent::Streams { streams, watching } => {
                        stream_updates.push((streams, watching));
                    }
                    _ => {}
                }
            }
            assert!(saw_snapshot_flag);
            assert_eq!(
                stream_updates.last(),
                Some(&(
                    vec![crate::streams::stream_view(&stream_info("s1", 2, "Screen"))],
                    None
                ))
            );
        })
        .await;
    }

    #[tokio::test]
    async fn pre_join_streamer_visible_when_snapshot_arrives_after_500ms_snapshot_first() {
        run_local(async {
            let streams = FakeStreams::new();
            let mut actor = actor_with_streams(&streams);

            actor.commit_snapshot(
                vec![],
                vec![ClientView::from(client_info(1, 5, "Self"))],
                true,
            );
            let mut events = actor.events.subscribe();

            actor.handle_view_snapshot(
                Vec::new(),
                vec![
                    client_info(1, 0, "Self"),
                    ClientInfo {
                        is_streaming: Some(true),
                        ..client_info(2, 5, "Streamer")
                    },
                ],
            );
            pump_actor_signals(&mut actor).await;
            assert!(drain_stream_events(&mut events).is_empty());

            streams.emit_started(stream_info("s1", 2, "Screen"));
            pump_actor_signals(&mut actor).await;
            let stream_updates = drain_stream_events(&mut events);
            assert_eq!(
                stream_updates,
                vec![(
                    vec![crate::streams::stream_view(&stream_info("s1", 2, "Screen"))],
                    None
                )]
            );
        })
        .await;
    }

    #[tokio::test]
    async fn switching_into_channel_with_existing_streamer_projects_cached_streams() {
        run_local(async {
            let streams = FakeStreams::new();
            let mut actor = actor_with_streams(&streams);
            actor.directory.set_subscribed_all_channels(true);
            let epoch = actor.connection_epoch;

            actor.handle_view_snapshot(
                Vec::new(),
                vec![
                    client_info(1, 0, "Self"),
                    ClientInfo {
                        is_streaming: Some(true),
                        ..client_info(9, 8, "Ch8Streamer")
                    },
                    ClientInfo {
                        is_streaming: Some(true),
                        ..client_info(12, 9, "Ch9Streamer")
                    },
                    ClientInfo {
                        is_streaming: Some(true),
                        ..client_info(50, 5, "Ch5Streamer")
                    },
                ],
            );
            let mut events = actor.events.subscribe();
            streams.emit_started(stream_info("s-ch5", 50, "Ch5"));
            streams.emit_started(stream_info("s-ch8", 9, "Ch8"));
            streams.emit_started(stream_info("s-ch9", 12, "Ch9"));
            pump_actor_signals(&mut actor).await;

            let initial = drain_stream_events(&mut events);
            let latest_initial = initial.last().expect("initial projection").0.clone();
            assert!(latest_initial.iter().any(|s| s.id == "s-ch5"));
            assert!(!latest_initial.iter().any(|s| s.id == "s-ch8"));
            assert!(!latest_initial.iter().any(|s| s.id == "s-ch9"));

            join_stream_command(&mut actor, "s-ch5", 50)
                .await
                .expect("join s-ch5");
            pump_actor_signals(&mut actor).await;

            let mut events = actor.events.subscribe();
            actor
                .handle_signal(SessionSignal::ClientMoved {
                    epoch,
                    id: 1,
                    channel_id: 8,
                })
                .await;
            pump_actor_signals(&mut actor).await;

            let mut ended = None;
            let mut projected = Vec::new();
            while let Ok(event) = events.try_recv() {
                match event {
                    SessionEvent::StreamEnded { stream_id, reason } => {
                        ended = Some((stream_id, reason));
                    }
                    SessionEvent::Streams { streams, watching } => {
                        projected.push((streams, watching));
                    }
                    _ => {}
                }
            }
            assert_eq!(ended, Some(("s-ch5".into(), StreamEndReason::SelfMoved)));
            assert_eq!(
                projected.last(),
                Some(&(
                    vec![crate::streams::stream_view(&stream_info("s-ch8", 9, "Ch8"))],
                    None
                ))
            );

            actor
                .handle_signal(SessionSignal::ClientMoved {
                    epoch,
                    id: 1,
                    channel_id: 9,
                })
                .await;
            pump_actor_signals(&mut actor).await;
            let next = drain_stream_events(&mut events);
            assert_eq!(
                next.last(),
                Some(&(
                    vec![crate::streams::stream_view(&stream_info(
                        "s-ch9", 12, "Ch9"
                    ))],
                    None
                ))
            );
        })
        .await;
    }

    #[tokio::test]
    async fn switching_channel_after_subscribe_all_failure_handles_enter_and_stream_either_order() {
        run_local(async {
            let streams = FakeStreams::new();
            let mut actor = actor_with_streams(&streams);
            actor.directory.set_subscribed_all_channels(false);
            let epoch = actor.connection_epoch;

            actor
                .handle_signal(SessionSignal::ClientMoved {
                    epoch,
                    id: 1,
                    channel_id: 8,
                })
                .await;

            let mut events = actor.events.subscribe();
            actor
                .handle_signal(SessionSignal::ClientJoined {
                    epoch,
                    client: ClientView::from(ClientInfo {
                        is_streaming: Some(true),
                        ..client_info(9, 8, "Peer9")
                    }),
                    avatar_hash: None,
                })
                .await;
            streams.emit_started(stream_info("s-unsub-1", 9, "Peer9Share"));
            pump_actor_signals(&mut actor).await;
            assert_eq!(
                drain_stream_events(&mut events).last(),
                Some(&(
                    vec![crate::streams::stream_view(&stream_info(
                        "s-unsub-1",
                        9,
                        "Peer9Share"
                    ))],
                    None
                ))
            );

            streams.emit_started(stream_info("s-unsub-2", 10, "Peer10Share"));
            pump_actor_signals(&mut actor).await;
            assert!(drain_stream_events(&mut events).is_empty());

            actor
                .handle_signal(SessionSignal::ClientJoined {
                    epoch,
                    client: ClientView::from(ClientInfo {
                        is_streaming: Some(true),
                        ..client_info(10, 8, "Peer10")
                    }),
                    avatar_hash: None,
                })
                .await;
            assert_eq!(
                drain_stream_events(&mut events).last(),
                Some(&(
                    vec![
                        crate::streams::stream_view(&stream_info("s-unsub-1", 9, "Peer9Share")),
                        crate::streams::stream_view(&stream_info("s-unsub-2", 10, "Peer10Share")),
                    ],
                    None
                ))
            );
        })
        .await;
    }

    #[tokio::test]
    async fn peer_move_leave_unsupported_and_reset_cleanup() {
        run_local(async {
            let streams = FakeStreams::new();
            streams.set_supported(false);
            let mut actor = actor_with_streams(&streams);
            let epoch = actor.connection_epoch;

            let err = join_stream_command(&mut actor, "missing", 2)
                .await
                .expect_err("unsupported server should reject join_stream");
            assert!(matches!(err, SessionError::Stream(_)));

            streams.set_supported(true);
            actor.handle_view_snapshot(
                Vec::new(),
                vec![
                    client_info(1, 0, "Self"),
                    ClientInfo {
                        is_streaming: Some(true),
                        ..client_info(2, 5, "Streamer")
                    },
                ],
            );
            let mut events = actor.events.subscribe();
            streams.emit_started(stream_info("s1", 2, "Screen"));
            pump_actor_signals(&mut actor).await;
            assert_eq!(
                drain_stream_events(&mut events)
                    .last()
                    .map(|(s, _)| s.len()),
                Some(1)
            );

            for _ in 0..2 {
                streams.emit_stream_event(StreamsEvent::Error(StreamError::Unsupported(
                    StreamsUnsupportedError {
                        version: "3.13.7".into(),
                        extensions: Vec::new(),
                    },
                )));
                pump_actor_signals(&mut actor).await;
            }
            let unsupported_logs = std::iter::from_fn(|| events.try_recv().ok())
                .filter(|event| {
                    matches!(event, SessionEvent::Log { level, message }
                        if level == "info" && message.contains("TS6"))
                })
                .count();
            assert_eq!(unsupported_logs, 1);

            streams.set_watch_hook(Box::new(|_stream_id, _options| {
                Box::pin(async move {
                    Err(StreamError::JoinDenied(
                        tsclient_rs::stream::StreamJoinDeniedError {
                            stream_id: "s1".into(),
                            server_message: "busy".into(),
                        },
                    ))
                })
            }));
            join_stream_command(&mut actor, "s1", 2)
                .await
                .expect("join accepted locally");
            pump_actor_signals(&mut actor).await;
            let ended_reasons: Vec<_> = std::iter::from_fn(|| events.try_recv().ok())
                .filter_map(|event| match event {
                    SessionEvent::StreamEnded { reason, .. } => Some(reason),
                    _ => None,
                })
                .collect();
            assert_eq!(ended_reasons, vec![StreamEndReason::Rejected]);

            actor
                .handle_signal(SessionSignal::ClientMoved {
                    epoch,
                    id: 2,
                    channel_id: 99,
                })
                .await;
            assert_eq!(
                drain_stream_events(&mut events)
                    .last()
                    .map(|(s, _)| s.len()),
                Some(0)
            );

            actor
                .handle_signal(SessionSignal::ClientMoved {
                    epoch,
                    id: 2,
                    channel_id: 5,
                })
                .await;
            streams.set_watch_hook(Box::new(|_stream_id, options| {
                Box::pin(async move {
                    if let Some(abort) = options.abort {
                        abort.wait_for_abort().await;
                    }
                    Err(StreamError::Aborted)
                })
            }));
            join_stream_command(&mut actor, "s1", 2)
                .await
                .expect("join while connected");
            pump_actor_signals(&mut actor).await;
            while events.try_recv().is_ok() {}

            actor
                .handle_signal(SessionSignal::Disconnected {
                    epoch,
                    message: "gone".into(),
                    removed: None,
                    banned_connect: false,
                    should_retry: false,
                })
                .await;
            pump_actor_signals(&mut actor).await;
            let disconnect_events = drain_all_events(&mut events);
            assert!(disconnect_events.iter().any(|event| matches!(
                event,
                SessionEvent::StreamEnded {
                    stream_id,
                    reason: StreamEndReason::Disconnected
                } if stream_id == "s1"
            )));
            assert_eq!(
                disconnect_events
                    .iter()
                    .filter(|event| matches!(
                        event,
                        SessionEvent::Streams { streams, watching }
                            if streams.is_empty() && watching.is_none()
                    ))
                    .count(),
                1
            );
            assert!(streams.is_disposed());

            actor
                .handle_signal(SessionSignal::Disconnected {
                    epoch,
                    message: "gone".into(),
                    removed: None,
                    banned_connect: false,
                    should_retry: false,
                })
                .await;
            pump_actor_signals(&mut actor).await;
            assert!(
                !drain_all_events(&mut events)
                    .iter()
                    .any(|event| matches!(event, SessionEvent::Streams { .. }))
            );
        })
        .await;
    }

    #[tokio::test]
    async fn joining_cancel_awaits_graceful_cleanup_and_allows_immediate_rewatch() {
        run_local(async {
            let streams = FakeStreams::new();
            let mut actor = actor_with_streams(&streams);
            actor.handle_view_snapshot(
                Vec::new(),
                vec![
                    client_info(1, 5, "Self"),
                    ClientInfo {
                        is_streaming: Some(true),
                        ..client_info(2, 5, "Streamer")
                    },
                ],
            );
            streams.emit_started(stream_info("s1", 2, "Screen"));
            pump_actor_signals(&mut actor).await;

            let attempts = Arc::new(AtomicUsize::new(0));
            let first_abort_observed = Arc::new(AtomicBool::new(false));
            let first_cleanup_finished = Arc::new(AtomicBool::new(false));
            let second_abort_observed = Arc::new(AtomicBool::new(false));
            let dropped_unexpectedly = Arc::new(AtomicBool::new(false));
            let (release_tx, release_rx) = oneshot::channel::<()>();
            let release_rx = Arc::new(Mutex::new(Some(release_rx)));

            struct CancelDropGuard(Arc<AtomicBool>, bool);
            impl Drop for CancelDropGuard {
                fn drop(&mut self) {
                    if !self.1 {
                        self.0.store(true, Ordering::Release);
                    }
                }
            }

            streams.set_watch_hook(Box::new({
                let attempts = Arc::clone(&attempts);
                let first_abort_observed = Arc::clone(&first_abort_observed);
                let first_cleanup_finished = Arc::clone(&first_cleanup_finished);
                let second_abort_observed = Arc::clone(&second_abort_observed);
                let dropped_unexpectedly = Arc::clone(&dropped_unexpectedly);
                let release_rx = Arc::clone(&release_rx);
                move |_stream_id, options| {
                    let attempt = attempts.fetch_add(1, Ordering::AcqRel) + 1;
                    let first_abort_observed = Arc::clone(&first_abort_observed);
                    let first_cleanup_finished = Arc::clone(&first_cleanup_finished);
                    let second_abort_observed = Arc::clone(&second_abort_observed);
                    let dropped_unexpectedly = Arc::clone(&dropped_unexpectedly);
                    let release_rx = Arc::clone(&release_rx);
                    let abort = options.abort.expect("watch abort signal");
                    Box::pin(async move {
                        let mut guard = CancelDropGuard(dropped_unexpectedly, false);
                        abort.wait_for_abort().await;
                        if attempt == 1 {
                            first_abort_observed.store(true, Ordering::Release);
                            let rx = release_rx.lock().unwrap().take();
                            if let Some(rx) = rx {
                                let _ = rx.await;
                            }
                            first_cleanup_finished.store(true, Ordering::Release);
                        } else {
                            second_abort_observed.store(true, Ordering::Release);
                        }
                        guard.1 = true;
                        Err(StreamError::Aborted)
                    })
                }
            }));

            join_stream_command(&mut actor, "s1", 2)
                .await
                .expect("first join");
            tokio::task::yield_now().await;
            assert_eq!(attempts.load(Ordering::Acquire), 1);

            let mut events = actor.events.subscribe();
            let (leave_tx, mut leave_rx) = oneshot::channel();
            actor
                .handle(SessionCommand::LeaveStream {
                    stream_id: "s1".into(),
                    reply: leave_tx,
                })
                .await;
            assert!(drain_all_events(&mut events).iter().any(|ev| matches!(
                ev,
                SessionEvent::StreamEnded {
                    stream_id,
                    reason: StreamEndReason::Left
                } if stream_id == "s1"
            )));
            tokio::task::yield_now().await;
            assert!(first_abort_observed.load(Ordering::Acquire));
            assert!(!first_cleanup_finished.load(Ordering::Acquire));
            assert!(!dropped_unexpectedly.load(Ordering::Acquire));
            assert!(leave_rx.try_recv().is_err());

            join_stream_command(&mut actor, "s1", 2)
                .await
                .expect("immediate rewatch should not hit already-watching");
            tokio::task::yield_now().await;
            assert_eq!(attempts.load(Ordering::Acquire), 1);

            let _ = release_tx.send(());
            pump_actor_signals(&mut actor).await;
            assert!(leave_rx.await.expect("leave reply").is_ok());
            assert!(first_cleanup_finished.load(Ordering::Acquire));
            assert_eq!(attempts.load(Ordering::Acquire), 2);

            let epoch = actor.connection_epoch;
            actor
                .handle_signal(SessionSignal::ClientMoved {
                    epoch,
                    id: 1,
                    channel_id: 9,
                })
                .await;
            pump_actor_signals(&mut actor).await;
            assert!(second_abort_observed.load(Ordering::Acquire));
            assert!(!dropped_unexpectedly.load(Ordering::Acquire));
        })
        .await;
    }

    #[tokio::test]
    async fn peer_moved_and_client_updated_refresh_missing_streams() {
        run_local(async {
            let streams = FakeStreams::new();
            let mut actor = actor_with_streams(&streams);
            actor.handle_view_snapshot(
                Vec::new(),
                vec![
                    client_info(1, 5, "Self"),
                    client_info(2, 9, "Peer2"),
                    client_info(3, 5, "Peer3"),
                ],
            );
            let mut events = actor.events.subscribe();
            streams.emit_started(stream_info("s3", 3, "Existing"));
            pump_actor_signals(&mut actor).await;
            let epoch = actor.connection_epoch;

            actor
                .handle_signal(SessionSignal::ClientMoved {
                    epoch,
                    id: 2,
                    channel_id: 5,
                })
                .await;
            actor
                .handle_signal(SessionSignal::ClientMoved {
                    epoch,
                    id: 3,
                    channel_id: 5,
                })
                .await;
            actor
                .handle_signal(SessionSignal::ClientMoved {
                    epoch,
                    id: 2,
                    channel_id: 9,
                })
                .await;

            assert_eq!(streams.refreshed(), vec![2]);
            let updates = drain_stream_events(&mut events);
            let last = updates.last().expect("stream projection update").0.clone();
            assert_eq!(last.len(), 1);
            assert_eq!(last[0].id, "s3");

            actor
                .handle_signal(SessionSignal::ClientUpdated {
                    epoch,
                    event: Box::new(tsclient_rs::ClientUpdatedEvent {
                        id: 2,
                        changes: tsclient_rs::ClientChanges {
                            input_muted: tsclient_rs::Patch::Set(true),
                            ..Default::default()
                        },
                        current: Some(ClientInfo {
                            input_muted: Some(true),
                            ..client_info(2, 9, "Peer2")
                        }),
                        invoker_id: 0,
                        invoker_name: String::new(),
                        invoker_uid: String::new(),
                    }),
                })
                .await;
            assert_eq!(streams.refreshed(), vec![2]);

            actor
                .handle_signal(SessionSignal::ClientMoved {
                    epoch,
                    id: 3,
                    channel_id: 8,
                })
                .await;
            let updates = drain_stream_events(&mut events);
            assert_eq!(updates.last().map(|(s, _)| s.len()), Some(0));
        })
        .await;
    }

    #[tokio::test]
    async fn stream_commands_do_not_block_actor_and_reject_stale_epochs() {
        run_local(async {
            let streams = FakeStreams::new();
            streams.set_publish_pending(true);
            let mut actor = actor_with_streams(&streams);
            let epoch = actor.connection_epoch;

            let (share_tx, share_rx) = oneshot::channel();
            actor
                .handle(SessionCommand::StartScreenShare {
                    name: "Screen".into(),
                    audio: true,
                    bitrate: 2_500_000,
                    viewer_limit: 0,
                    reply: share_tx,
                })
                .await;
            tokio::task::yield_now().await;
            assert_eq!(streams.publish_options().len(), 1);
            assert_eq!(streams.publish_options()[0].name, "Screen");

            actor
                .handle_signal(SessionSignal::ClientMoved {
                    epoch,
                    id: 1,
                    channel_id: 9,
                })
                .await;

            let (mute_tx, mute_rx) = oneshot::channel();
            actor
                .handle(SessionCommand::SetMuted {
                    muted: true,
                    reply: mute_tx,
                })
                .await;
            assert!(mute_rx.await.expect("mute reply").is_ok());

            let (cmd_tx, cmd_rx) = oneshot::channel();
            actor
                .handle_signal(SessionSignal::StreamCommandFinished {
                    epoch,
                    stream_epoch: 0,
                    require_matching_epoch: true,
                    outcome: Ok(()),
                    reply: cmd_tx,
                })
                .await;
            assert!(cmd_rx.await.expect("cmd reply").is_err());

            let (resp_tx, resp_rx) = oneshot::channel();
            actor
                .handle_signal(SessionSignal::StreamJoinResponseResolved(
                    StreamJoinResponse {
                        epoch,
                        stream_epoch: 0,
                        stream_id: "s1".into(),
                        viewer_clid: 2,
                        request_token: 1,
                        accept: true,
                        outcome: Ok(None),
                        reply: resp_tx,
                    },
                ))
                .await;
            assert!(resp_rx.await.expect("join response reply").is_err());

            let (fin_tx, fin_rx) = oneshot::channel();
            actor
                .handle_signal(SessionSignal::StreamCommandFinished {
                    epoch,
                    stream_epoch: 0,
                    require_matching_epoch: false,
                    outcome: Ok(()),
                    reply: fin_tx,
                })
                .await;
            assert!(fin_rx.await.expect("leave finish reply").is_ok());

            pump_actor_signals(&mut actor).await;
            assert!(share_rx.await.expect("share reply").is_err());
        })
        .await;
    }

    #[tokio::test]
    async fn client_joined_preserves_is_streaming() {
        run_local(async {
            let streams = FakeStreams::new();
            let mut actor = actor_with_streams(&streams);

            let mut events = actor.events.subscribe();
            let mut joined = ClientView::from(client_info(7, 5, "Streamer"));
            joined.is_streaming = true;
            actor
                .handle_signal(SessionSignal::ClientJoined {
                    epoch: actor.connection_epoch,
                    client: joined,
                    avatar_hash: None,
                })
                .await;

            let emitted = std::iter::from_fn(|| events.try_recv().ok())
                .find_map(|event| match event {
                    SessionEvent::ClientJoined(view) => Some(view),
                    _ => None,
                })
                .expect("expected ClientJoined event");
            assert_eq!(emitted.id, 7);
            assert!(emitted.is_streaming);
        })
        .await;
    }

    #[tokio::test]
    async fn rejoining_accepted_viewer_without_left_cleans_old_viewer_and_ignores_late_closed() {
        run_local(async {
            let streams = FakeStreams::new();
            let mut actor = actor_with_streams(&streams);
            start_share_command(&mut actor, "pub-reconn", 0)
                .await
                .expect("start share");
            let published = streams.last_published();
            let stream_id = published.id.clone();

            let (peer1_handle, peer1) = fake_viewer_peer(&stream_id);
            let (req1, req1_ctrl) = fake_join_request(42, Ok(peer1_handle));
            published.emit_request(req1);
            pump_actor_signals(&mut actor).await;
            assert!(
                respond_join_command(
                    &mut actor,
                    42,
                    true,
                    "v=0\r\nm=video 9\r\na=ice-ufrag:offer1"
                )
                .await
                .is_ok()
            );
            assert_eq!(
                req1_ctrl.offers_seen(),
                vec!["v=0\r\nm=video 9\r\na=ice-ufrag:offer1"]
            );

            let mut events = actor.events.subscribe();
            let (peer2_handle, peer2) = fake_viewer_peer(&stream_id);
            let (req2, req2_ctrl) = fake_join_request(42, Ok(peer2_handle));
            published.emit_request(req2);
            pump_actor_signals(&mut actor).await;

            let immediate_events = drain_all_events(&mut events);
            let left_pos = immediate_events
                .iter()
                .position(|ev| {
                    matches!(
                        ev,
                        SessionEvent::StreamViewerLeft { stream_id: sid, viewer_clid: 42 }
                            if *sid == stream_id
                    )
                })
                .expect("expected StreamViewerLeft before StreamViewerJoinRequested");
            let req_pos = immediate_events
                .iter()
                .position(|ev| {
                    matches!(
                        ev,
                        SessionEvent::StreamViewerJoinRequested { stream_id: sid, viewer_clid: 42 }
                            if *sid == stream_id
                    )
                })
                .expect("expected StreamViewerJoinRequested");
            assert!(left_pos < req_pos);

            // 迟到的旧 PeerEvent::Closed 与迟到的总线 ViewerLeft 不得误删新请求。
            peer1.emit(PeerEvent::Closed(tsclient_rs::stream::PeerClosed {
                cause: tsclient_rs::stream::PeerCloseCause::Left,
                reason: None,
            }));
            streams.emit_stream_event(StreamsEvent::ViewerLeft(StreamViewerEvent {
                info: stream_info(&stream_id, 1, "Screen"),
                client_id: 42,
            }));
            pump_actor_signals(&mut actor).await;
            assert!(
                !drain_all_events(&mut events)
                    .iter()
                    .any(|ev| matches!(ev, SessionEvent::StreamViewerLeft { .. }))
            );

            assert!(
                respond_join_command(
                    &mut actor,
                    42,
                    true,
                    "v=0\r\nm=video 9\r\na=ice-ufrag:offer2"
                )
                .await
                .is_ok()
            );
            assert_eq!(
                req2_ctrl.offers_seen(),
                vec!["v=0\r\nm=video 9\r\na=ice-ufrag:offer2"]
            );

            peer2.emit(PeerEvent::Answer(
                "v=0\r\nm=video 9\r\na=ice-ufrag:answer2".into(),
            ));
            peer2.emit(PeerEvent::Candidate(IceCandidate {
                candidate: "candidate:1 1 udp 2122260223 192.0.2.2 50000 typ host".into(),
                sdp_mid: Some("0".into()),
                sdp_m_line_index: Some(0),
            }));
            pump_actor_signals(&mut actor).await;

            assert!(
                publisher_ice_command(
                    &mut actor,
                    42,
                    "candidate:2 1 udp 2122260223 198.51.100.3 50001 typ srflx",
                    Some("0"),
                    Some(0),
                )
                .await
                .is_ok()
            );
            let signal_events = drain_all_events(&mut events);
            assert!(signal_events.iter().any(|ev| matches!(
                ev,
                SessionEvent::PublisherSignalReceived {
                    viewer_clid: 42,
                    signal: PublisherSignal::Answer { .. },
                    ..
                }
            )));
            assert!(signal_events.iter().any(|ev| matches!(
                ev,
                SessionEvent::PublisherSignalReceived {
                    viewer_clid: 42,
                    signal: PublisherSignal::IceCandidate { .. },
                    ..
                }
            )));
            assert!(peer1.candidates().is_empty());
            assert_eq!(peer2.candidates().len(), 1);
        })
        .await;
    }

    #[tokio::test]
    async fn publisher_signaling_logs_info_and_warn_without_full_sdp() {
        run_local(async {
            let streams = FakeStreams::new();
            let mut actor = actor_with_streams(&streams);
            start_share_command(&mut actor, "pub-logs", 0)
                .await
                .expect("start share");
            let published = streams.last_published();
            let stream_id = published.id.clone();

            let mut events = actor.events.subscribe();
            let mut logs: Vec<(String, String)> = Vec::new();
            let collect_logs = |events: &mut broadcast::Receiver<SessionEvent>,
                                logs: &mut Vec<(String, String)>| {
                while let Ok(ev) = events.try_recv() {
                    if let SessionEvent::Log { level, message } = ev {
                        logs.push((level, message));
                    }
                }
            };

            let (peer_ok_handle, peer_ok) = fake_viewer_peer(&stream_id);
            let (req_ok, _req_ok_ctrl) = fake_join_request(77, Ok(peer_ok_handle));
            published.emit_request(req_ok);
            pump_actor_signals(&mut actor).await;
            collect_logs(&mut events, &mut logs);

            let offer_sdp = "v=0\r\nm=video 9\r\na=ice-ufrag:secret-offer-ufrag";
            assert!(
                respond_join_command(&mut actor, 77, true, offer_sdp)
                    .await
                    .is_ok()
            );
            collect_logs(&mut events, &mut logs);

            let answer_sdp = "v=0\r\nm=video 9\r\na=ice-ufrag:secret-answer-ufrag";
            peer_ok.emit(PeerEvent::Answer(answer_sdp.into()));
            peer_ok.emit(PeerEvent::Candidate(IceCandidate {
                candidate: "candidate:recv 1 udp 1 192.0.2.1 5000 typ host".into(),
                sdp_mid: Some("0".into()),
                sdp_m_line_index: Some(0),
            }));
            pump_actor_signals(&mut actor).await;
            collect_logs(&mut events, &mut logs);

            assert!(
                publisher_ice_command(
                    &mut actor,
                    77,
                    "candidate:send-ok 1 udp 1 192.0.2.2 5001 typ host",
                    Some("0"),
                    Some(0),
                )
                .await
                .is_ok()
            );
            collect_logs(&mut events, &mut logs);

            peer_ok.set_send_error(Some(StreamError::NotConnected));
            assert!(
                publisher_ice_command(
                    &mut actor,
                    77,
                    "candidate:send-err 1 udp 1 192.0.2.3 5002 typ host",
                    Some("0"),
                    Some(0),
                )
                .await
                .is_err()
            );
            collect_logs(&mut events, &mut logs);

            assert!(
                respond_join_command(&mut actor, 99, true, "v=0\r\n")
                    .await
                    .is_err()
            );
            collect_logs(&mut events, &mut logs);

            let (req_fail, _) = fake_join_request(88, Err(StreamError::NotConnected));
            published.emit_request(req_fail);
            pump_actor_signals(&mut actor).await;
            assert!(
                respond_join_command(&mut actor, 88, true, offer_sdp)
                    .await
                    .is_err()
            );
            collect_logs(&mut events, &mut logs);

            let (ans_tx, ans_rx) = oneshot::channel();
            actor
                .handle(SessionCommand::SendStreamAnswer {
                    stream_id: "missing-stream".into(),
                    target_clid: 55,
                    sdp: answer_sdp.into(),
                    reply: ans_tx,
                })
                .await;
            assert!(ans_rx.await.expect("answer reply").is_err());
            collect_logs(&mut events, &mut logs);

            for (_, msg) in &logs {
                assert!(
                    !msg.contains("secret-offer-ufrag") && !msg.contains("secret-answer-ufrag"),
                    "log leaked full SDP: {msg}"
                );
            }

            assert!(logs.iter().any(|(lvl, msg)| {
                lvl == "info"
                    && msg.contains("notifyjoinstreamrequest")
                    && msg.contains("viewer_clid=77")
            }));
            assert!(logs.iter().any(|(lvl, msg)| {
                lvl == "info"
                    && msg.contains("respondjoinstreamrequest")
                    && msg.contains("viewer_clid=77")
            }));
            assert!(logs.iter().any(|(lvl, msg)| {
                lvl == "info" && msg.contains("Answer") && msg.contains("viewer_clid=77")
            }));
            assert!(logs.iter().any(|(lvl, msg)| {
                lvl == "info" && msg.contains("iceCandidate") && msg.contains("viewer_clid=77")
            }));
            assert!(logs.iter().any(|(lvl, msg)| {
                lvl == "warn" && msg.contains("iceCandidate") && msg.contains("viewer_clid=77")
            }));
            assert!(logs.iter().any(|(lvl, msg)| {
                lvl == "warn"
                    && msg.contains("respondjoinstreamrequest")
                    && msg.contains("viewer_clid=99")
            }));
            assert!(logs.iter().any(|(lvl, msg)| {
                lvl == "warn"
                    && msg.contains("respondjoinstreamrequest")
                    && msg.contains("viewer_clid=88")
            }));
            assert!(logs.iter().any(|(lvl, msg)| {
                lvl == "warn" && msg.contains("Answer") && msg.contains("target_clid=55")
            }));
        })
        .await;
    }

    #[tokio::test]
    async fn respond_stream_join_request_enforces_viewer_limit_and_denies_excess_viewer() {
        run_local(async {
            let streams = FakeStreams::new();
            let mut actor = actor_with_streams(&streams);
            start_share_command(&mut actor, "pub-limit", 2)
                .await
                .expect("start share");
            let published = streams.last_published();
            let stream_id = published.id.clone();

            for clid in [101, 102] {
                let (peer_handle, _peer) = fake_viewer_peer(&stream_id);
                let (req, _req_ctrl) = fake_join_request(clid, Ok(peer_handle));
                published.emit_request(req);
                pump_actor_signals(&mut actor).await;
                assert!(
                    respond_join_command(&mut actor, clid, true, "v=0\r\nm=video 9\r\n")
                        .await
                        .is_ok()
                );
            }

            let (peer3_handle, _peer3) = fake_viewer_peer(&stream_id);
            let (req3, req3_ctrl) = fake_join_request(103, Ok(peer3_handle));
            published.emit_request(req3);
            pump_actor_signals(&mut actor).await;
            let err = respond_join_command(&mut actor, 103, true, "v=0\r\nm=video 9\r\n")
                .await
                .expect_err("3rd viewer must fail");
            assert!(
                matches!(err, SessionError::Stream(ref msg) if msg.contains("viewer limit")),
                "unexpected error: {err:?}"
            );
            assert_eq!(req3_ctrl.state(), JoinRequestState::Denied);
            assert!(
                respond_join_command(&mut actor, 103, true, "v=0\r\nm=video 9\r\n")
                    .await
                    .is_err()
            );

            assert!(stop_share_command(&mut actor).await.is_ok());
            assert_eq!(published.stop_reasons(), vec![0]);

            start_share_command(&mut actor, "pub-unlimited", 0)
                .await
                .expect("start unlimited share");
            let published_unlimited = streams.last_published();
            let stream_id = published_unlimited.id.clone();
            let mut peers = Vec::new();
            for clid in 201..=206 {
                let (peer_handle, peer) = fake_viewer_peer(&stream_id);
                let (req, _req_ctrl) = fake_join_request(clid, Ok(peer_handle));
                published_unlimited.emit_request(req);
                pump_actor_signals(&mut actor).await;
                assert!(
                    respond_join_command(&mut actor, clid, true, "v=0\r\nm=video 9\r\n")
                        .await
                        .is_ok()
                );
                peers.push(peer);
            }
            assert!(peers.iter().all(|peer| !peer.closed()));
            assert_eq!(streams.published_count(), 2);
        })
        .await;
    }

    #[tokio::test]
    async fn kick_stream_viewer_and_pending_request_closure_emit_events() {
        run_local(async {
            let streams = FakeStreams::new();
            let mut actor = actor_with_streams(&streams);
            start_share_command(&mut actor, "pub-kick", 0)
                .await
                .expect("start share");
            let published = streams.last_published();
            let stream_id = published.id.clone();

            let (peer_handle, peer) = fake_viewer_peer(&stream_id);
            let (req, _req_ctrl) = fake_join_request(42, Ok(peer_handle));
            published.emit_request(req);
            pump_actor_signals(&mut actor).await;
            assert!(
                respond_join_command(&mut actor, 42, true, "v=0\r\nm=video 9\r\n")
                    .await
                    .is_ok()
            );
            let mut events = actor.events.subscribe();

            let (kick_tx, kick_rx) = oneshot::channel();
            actor
                .handle(SessionCommand::KickStreamViewer {
                    viewer_clid: 42,
                    reply: kick_tx,
                })
                .await;
            pump_actor_signals(&mut actor).await;
            assert!(kick_rx.await.expect("kick reply").is_ok());
            assert_eq!(peer.kicks(), vec![1]);
            assert!(peer.closed());
            let kicked_events = drain_all_events(&mut events);
            assert!(kicked_events.iter().any(|ev| matches!(
                ev,
                SessionEvent::StreamViewerLeft { stream_id: sid, viewer_clid: 42 }
                    if *sid == stream_id
            )));

            let (peer_pending_handle, _peer_pending) = fake_viewer_peer(&stream_id);
            let (req_pending, req_pending_ctrl) = fake_join_request(43, Ok(peer_pending_handle));
            published.emit_request(req_pending);
            pump_actor_signals(&mut actor).await;
            while events.try_recv().is_ok() {}

            req_pending_ctrl.close(JoinRequestCloseCause::Withdrawn);
            pump_actor_signals(&mut actor).await;
            let closed_events = drain_all_events(&mut events);
            assert!(closed_events.iter().any(|ev| matches!(
                ev,
                SessionEvent::StreamViewerLeft { stream_id: sid, viewer_clid: 43 }
                    if *sid == stream_id
            )));

            let (unknown_tx, unknown_rx) = oneshot::channel();
            actor
                .handle(SessionCommand::KickStreamViewer {
                    viewer_clid: 999,
                    reply: unknown_tx,
                })
                .await;
            assert!(unknown_rx.await.expect("unknown kick reply").is_err());
        })
        .await;
    }

    #[tokio::test]
    async fn deep_sleep_coalesces_idle_streams_view_and_keeps_publisher_live() {
        run_local(async {
            let streams = FakeStreams::new();
            let mut actor = actor_with_streams(&streams);
            actor.handle_view_snapshot(
                Vec::new(),
                vec![
                    client_info(1, 5, "Self"),
                    client_info(2, 5, "Peer2"),
                    client_info(3, 5, "Peer3"),
                ],
            );
            let mut events = actor.events.subscribe();
            set_power_mode_command(&mut actor, PowerMode::DeepSleep).await;

            streams.emit_started(stream_info("remote-1", 2, "Game"));
            pump_actor_signals(&mut actor).await;
            assert!(drain_stream_events(&mut events).is_empty());

            set_power_mode_command(&mut actor, PowerMode::Foreground).await;
            let foreground_updates = drain_stream_events(&mut events);
            assert!(foreground_updates.iter().any(|(streams, watching)| {
                watching.is_none() && streams.iter().any(|s| s.id == "remote-1")
            }));

            start_share_command(&mut actor, "pub-live", 0)
                .await
                .expect("start share");
            let published = streams.last_published();
            let stream_id = published.id.clone();
            set_power_mode_command(&mut actor, PowerMode::DeepSleep).await;
            while events.try_recv().is_ok() {}

            let (peer_handle, _peer) = fake_viewer_peer(&stream_id);
            let (req, _req_ctrl) = fake_join_request(88, Ok(peer_handle));
            published.emit_request(req);
            pump_actor_signals(&mut actor).await;
            let join_requested = drain_all_events(&mut events);
            assert!(join_requested.iter().any(|ev| matches!(
                ev,
                SessionEvent::StreamViewerJoinRequested {
                    stream_id: sid,
                    viewer_clid: 88
                } if *sid == stream_id
            )));
            assert!(
                respond_join_command(&mut actor, 88, true, "v=0\r\nm=video 9\r\n")
                    .await
                    .is_ok()
            );

            streams.emit_started(stream_info("remote-2", 3, "Co-streamer"));
            pump_actor_signals(&mut actor).await;
            let updates = drain_stream_events(&mut events);
            assert!(
                updates
                    .iter()
                    .any(|(streams, _)| { streams.iter().any(|s| s.id == "remote-2") })
            );
        })
        .await;
    }

    #[tokio::test]
    async fn deep_sleep_keeps_active_watch_live_and_emits_watch_end_cleanly() {
        run_local(async {
            let streams = FakeStreams::new();
            let mut actor = actor_with_streams(&streams);
            actor.handle_view_snapshot(
                Vec::new(),
                vec![
                    client_info(1, 5, "Self"),
                    client_info(2, 5, "Streamer"),
                    client_info(3, 5, "Peer3"),
                ],
            );
            streams.emit_started(stream_info("watch-live", 2, "Movie"));
            pump_actor_signals(&mut actor).await;

            let (view_handle, view_ctrl) =
                fake_watched_stream("watch-live", 2, "v=0\r\nm=video 9\r\n");
            streams.set_watch_hook(Box::new(move |_stream_id, _options| {
                let view = view_handle.clone();
                Box::pin(async move { Ok(view) })
            }));
            let mut events = actor.events.subscribe();
            join_stream_command(&mut actor, "watch-live", 2)
                .await
                .expect("join watch-live");
            pump_actor_signals(&mut actor).await;
            let join_events = drain_all_events(&mut events);
            assert!(join_events.iter().any(|ev| matches!(
                ev,
                SessionEvent::StreamOffer { stream_id, .. } if stream_id == "watch-live"
            )));

            view_ctrl.emit(PeerEvent::Candidate(IceCandidate {
                candidate: "candidate:watch 1 udp 1 192.0.2.9 5000 typ host".into(),
                sdp_mid: Some("0".into()),
                sdp_m_line_index: Some(0),
            }));
            pump_actor_signals(&mut actor).await;
            let (answer_tx, answer_rx) = oneshot::channel();
            actor
                .handle(SessionCommand::SendStreamAnswer {
                    stream_id: "watch-live".into(),
                    target_clid: 2,
                    sdp: "v=0 answer".into(),
                    reply: answer_tx,
                })
                .await;
            pump_actor_signals(&mut actor).await;
            assert!(answer_rx.await.expect("answer reply").is_ok());
            let (cand_tx, cand_rx) = oneshot::channel();
            actor
                .handle(SessionCommand::SendStreamIceCandidate {
                    stream_id: "watch-live".into(),
                    target_clid: 2,
                    sdp: "candidate:watcher 1 udp 1 192.0.2.10 5001 typ host".into(),
                    mid: Some("0".into()),
                    m_line: Some(0),
                    reply: cand_tx,
                })
                .await;
            pump_actor_signals(&mut actor).await;
            assert!(cand_rx.await.expect("candidate reply").is_ok());
            let signaling_events = drain_all_events(&mut events);
            assert!(signaling_events.iter().any(|ev| matches!(
                ev,
                SessionEvent::StreamIceCandidate { stream_id, mid, .. }
                    if stream_id == "watch-live" && mid.as_deref() == Some("0")
            )));
            assert_eq!(view_ctrl.answers(), vec!["v=0 answer"]);
            assert_eq!(view_ctrl.candidates().len(), 1);

            set_power_mode_command(&mut actor, PowerMode::DeepSleep).await;
            while events.try_recv().is_ok() {}

            streams.emit_started(stream_info("peer-2", 3, "Extra"));
            pump_actor_signals(&mut actor).await;
            let live_updates = drain_stream_events(&mut events);
            assert!(live_updates.iter().any(|(streams, watching)| {
                watching.as_deref() == Some("watch-live")
                    && streams.iter().any(|s| s.id == "peer-2")
            }));

            streams.emit_stream_event(StreamsEvent::Stopped(StreamStoppedEvent {
                info: stream_info("watch-live", 2, "Movie"),
                cause: StreamEndCause::Stopped,
                reason: 0,
            }));
            pump_actor_signals(&mut actor).await;
            let end_events = drain_all_events(&mut events);
            assert!(end_events.iter().any(|ev| matches!(
                ev,
                SessionEvent::StreamEnded {
                    stream_id,
                    reason: StreamEndReason::SourceStopped
                } if stream_id == "watch-live"
            )));
            assert!(end_events.iter().any(|ev| matches!(
                ev,
                SessionEvent::Streams { streams, watching }
                    if watching.is_none() && !streams.iter().any(|s| s.id == "watch-live")
            )));
            assert_eq!(view_ctrl.leave_calls(), 1);
        })
        .await;
    }
}
