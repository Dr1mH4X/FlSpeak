use std::pin::Pin;

use tsclient_rs::stream::{
    JoinRequestCloseCause, JoinRequestEvent, JoinRequestState, PeerEvent, PublishOptions,
    WatchOptions,
};

use super::super::*;
use super::*;
use crate::actor::test_support::*;
use crate::streams::PublisherSignal;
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
    Arc::new(
        Client::new(
            tsclient_rs::generate_identity_sync(0).unwrap(),
            "127.0.0.1:9987".into(),
            "Self".into(),
            ClientOptions::default(),
        )
        .unwrap(),
    )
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
    leave_error: Mutex<Option<StreamError>>,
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

    fn set_leave_error(&self, error: Option<StreamError>) {
        *self.shared.leave_error.lock().unwrap() = error;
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
            if let Some(err) = shared.leave_error.lock().unwrap().clone() {
                return Err(err);
            }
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
        leave_error: Mutex::new(None),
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
}

fn fake_viewer_peer(stream_id: &str) -> (ViewerPeerHandle, FakeViewerPeerControl) {
    let (tx, rx) = mpsc::unbounded_channel();
    let shared = Arc::new(FakeViewerPeerShared {
        closed: AtomicBool::new(false),
        candidates: Mutex::new(Vec::new()),
        send_error: Mutex::new(None),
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
    stop_error: Mutex<Option<StreamError>>,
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

    fn set_stop_error(&self, error: Option<StreamError>) {
        *self.shared.stop_error.lock().unwrap() = error;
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
            if let Some(err) = self.shared.stop_error.lock().unwrap().clone() {
                return Err(err);
            }
            Ok(())
        })
    }
}

fn fake_published_stream(id: &str) -> (PublishedStreamHandle, FakePublishedControl) {
    let (tx, rx) = mpsc::unbounded_channel();
    let shared = Arc::new(FakePublishedShared {
        stop_reasons: Mutex::new(Vec::new()),
        stop_error: Mutex::new(None),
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
        ) -> Pin<Box<dyn Future<Output = Result<StreamViewHandle, StreamError>>>>
        + Send
        + Sync,
>;

struct FakeStreamsState {
    supported: bool,
    infos: std::collections::BTreeMap<String, StreamInfo>,
    bus_tx: Option<mpsc::UnboundedSender<StreamsEvent>>,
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

    fn watch_calls(&self) -> Vec<String> {
        self.state.lock().unwrap().watch_calls.clone()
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

    fn subscribe(&self) -> Box<dyn StreamEventSource<StreamsEvent>> {
        let (tx, rx) = mpsc::unbounded_channel();
        self.state.lock().unwrap().bus_tx = Some(tx);
        Box::new(ChannelSource { rx })
    }

    fn publish<'a>(
        &'a self,
        options: PublishOptions,
    ) -> Pin<Box<dyn Future<Output = Result<PublishedStreamHandle, StreamError>> + 'a>> {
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
                Err(StreamError::Aborted(None))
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
                Err(StreamError::Aborted(None))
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
                client: Box::new(ClientView::from(ClientInfo {
                    is_streaming: Some(true),
                    ..client_info(9, 8, "Peer9")
                })),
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
                client: Box::new(ClientView::from(ClientInfo {
                    is_streaming: Some(true),
                    ..client_info(10, 8, "Peer10")
                })),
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
        assert!(matches!(err, SessionError::ScreenShareUnsupported));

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
                    family: tsclient_rs::ServerFamily::Ts3,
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
                Err(StreamError::Aborted(None))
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
                banned_connect: None,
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
                banned_connect: None,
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
                    Err(StreamError::Aborted(None))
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
                    invoker_id: 0,
                    invoker_name: String::new(),
                    invoker_uid: String::new(),
                }),
            })
            .await;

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
            .handle_signal(SessionSignal::StreamCommandFinished(StreamCommandFinish {
                op: "send_stream_answer",
                stream_id: "s1".into(),
                epoch,
                stream_epoch: 0,
                require_matching_epoch: true,
                outcome: Ok(()),
                reply: cmd_tx,
            }))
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
            .handle_signal(SessionSignal::StreamCommandFinished(StreamCommandFinish {
                op: "leave_stream",
                stream_id: "s1".into(),
                epoch,
                stream_epoch: 0,
                require_matching_epoch: false,
                outcome: Ok(()),
                reply: fin_tx,
            }))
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
                client: Box::new(joined),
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

        let (view_handle, view_ctrl) = fake_watched_stream("watch-live", 2, "v=0\r\nm=video 9\r\n");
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
            watching.as_deref() == Some("watch-live") && streams.iter().any(|s| s.id == "peer-2")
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

#[tokio::test]
async fn screen_share_sound_cues_cover_self_peer_start_join_stop_and_suppress_duplicates() {
    run_local(async {
        use crate::{SoundCueEventToggles, SoundCuesSettings};
        use audio::cues::SoundCueKind;

        let streams = FakeStreams::new();
        let mut actor = actor_with_streams(&streams);
        // Settle channel 5 roster so peer events in channel 5 are active while channel 9 is ignored.
        actor.handle_view_snapshot(
            Vec::new(),
            vec![
                client_info(1, 5, "Self"),
                client_info(2, 5, "PeerInChannel"),
                client_info(3, 9, "PeerOtherChannel"),
            ],
        );
        actor.played_cues.clear();

        // 1. Self starts publishing -> StreamStart once; server echo of own Started does not double-fire.
        start_share_command(&mut actor, "self-pub", 0)
            .await
            .expect("start share");
        let published = streams.last_published();
        let self_stream_id = published.id.clone();
        streams.emit_started(stream_info(&self_stream_id, 1, "self-pub"));
        pump_actor_signals(&mut actor).await;
        assert_eq!(actor.played_cues, vec![(SoundCueKind::StreamStart, false)]);
        actor.played_cues.clear();

        // 2. Viewer joins self's published share -> StreamJoin once on acceptance (not on rejection).
        let (peer_handle, _peer) = fake_viewer_peer(&self_stream_id);
        let (req_ok, _req_ok_ctrl) = fake_join_request(2, Ok(peer_handle));
        published.emit_request(req_ok);
        pump_actor_signals(&mut actor).await;
        assert!(actor.played_cues.is_empty());
        respond_join_command(&mut actor, 2, true, "v=0\r\nm=video 9\r\n")
            .await
            .expect("accept viewer");
        assert_eq!(actor.played_cues, vec![(SoundCueKind::StreamJoin, false)]);
        actor.played_cues.clear();

        // 3. Self stops publishing -> StreamStop once; server echo of own Stopped does not double-fire.
        stop_share_command(&mut actor).await.expect("stop share");
        streams.emit_stream_event(StreamsEvent::Stopped(StreamStoppedEvent {
            info: stream_info(&self_stream_id, 1, "self-pub"),
            cause: StreamEndCause::Stopped,
            reason: 0,
        }));
        pump_actor_signals(&mut actor).await;
        assert_eq!(actor.played_cues, vec![(SoundCueKind::StreamStop, false)]);
        actor.played_cues.clear();

        // 4. Peer in another channel starting/stopping stays silent; peer in same channel emits Start once.
        streams.emit_started(stream_info("other-ch-stream", 3, "Other"));
        streams.emit_stream_event(StreamsEvent::Stopped(StreamStoppedEvent {
            info: stream_info("other-ch-stream", 3, "Other"),
            cause: StreamEndCause::Stopped,
            reason: 0,
        }));
        pump_actor_signals(&mut actor).await;
        assert!(actor.played_cues.is_empty());

        streams.emit_started(stream_info("peer-live", 2, "Demo"));
        streams.emit_stream_event(StreamsEvent::Updated(stream_info(
            "peer-live",
            2,
            "Demo HD",
        )));
        pump_actor_signals(&mut actor).await;
        assert_eq!(actor.played_cues, vec![(SoundCueKind::StreamStart, false)]);
        actor.played_cues.clear();

        // 5. Self joins watching peer's stream -> StreamJoin; peer stopping emits a single StreamStop.
        let (view_handle, _view_ctrl) = fake_watched_stream("peer-live", 2, "v=0\r\nm=video 9\r\n");
        streams.set_watch_hook(Box::new(move |_stream_id, _options| {
            let view = view_handle.clone();
            Box::pin(async move { Ok(view) })
        }));
        join_stream_command(&mut actor, "peer-live", 2)
            .await
            .expect("join peer-live");
        pump_actor_signals(&mut actor).await;
        assert_eq!(actor.played_cues, vec![(SoundCueKind::StreamJoin, false)]);
        actor.played_cues.clear();

        streams.emit_stream_event(StreamsEvent::Stopped(StreamStoppedEvent {
            info: stream_info("peer-live", 2, "Demo HD"),
            cause: StreamEndCause::Stopped,
            reason: 0,
        }));
        pump_actor_signals(&mut actor).await;
        assert_eq!(actor.played_cues, vec![(SoundCueKind::StreamStop, false)]);
        actor.played_cues.clear();

        // 6. Disabling screen_share group suppresses live cues while preview still works.
        actor
            .set_sound_cues_config(
                SoundCuesSettings {
                    enabled: true,
                    volume_percent: 100,
                    events: SoundCueEventToggles {
                        screen_share: false,
                        ..Default::default()
                    },
                    custom_files: Default::default(),
                },
                false,
            )
            .unwrap();
        streams.emit_started(stream_info("peer-muted", 2, "Quiet"));
        pump_actor_signals(&mut actor).await;
        assert!(actor.played_cues.is_empty());
        actor.preview_sound_cue("stream_start".into()).unwrap();
        assert_eq!(actor.played_cues, vec![(SoundCueKind::StreamStart, true)]);
    })
    .await;
}

#[tokio::test]
async fn unsupported_server_rejects_start_and_join_synchronously_without_invoking_backend() {
    run_local(async {
        let streams = FakeStreams::new();
        streams.set_supported(false);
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

        let (share_tx, mut share_rx) = oneshot::channel();
        actor
            .handle(SessionCommand::StartScreenShare {
                name: "Screen".into(),
                audio: true,
                bitrate: 2_500_000,
                viewer_limit: 0,
                reply: share_tx,
            })
            .await;
        // Must fail synchronously before yielding or spawning publish.
        let share_err = share_rx
            .try_recv()
            .expect("start_screen_share must reply synchronously when unsupported")
            .expect_err("expected ScreenShareUnsupported");
        assert!(matches!(share_err, SessionError::ScreenShareUnsupported));
        assert!(streams.publish_options().is_empty());
        assert!(!actor.streams.has_active_publish());

        let join_existing_err = join_stream_command(&mut actor, "s1", 2)
            .await
            .expect_err("join_stream must reject even when stream info exists");
        assert!(matches!(
            join_existing_err,
            SessionError::ScreenShareUnsupported
        ));

        let join_missing_err = join_stream_command(&mut actor, "missing", 2)
            .await
            .expect_err("join_stream must reject missing stream as unsupported first");
        assert!(matches!(
            join_missing_err,
            SessionError::ScreenShareUnsupported
        ));
        assert!(streams.watch_calls().is_empty());
    })
    .await;
}

#[test]
fn connected_state_preserves_screen_share_supported_across_channel_moves() {
    let mut actor = audio_actor();
    actor.self_client_id = Some(1);
    actor.self_channel_id = 5;
    actor.set_state(SessionState::Connected {
        client_id: 1,
        channel_id: 5,
        screen_share_supported: true,
    });

    actor.apply_self_channel(9, None, None);
    assert_eq!(
        actor.state,
        SessionState::Connected {
            client_id: 1,
            channel_id: 9,
            screen_share_supported: true,
        }
    );

    actor.set_state(SessionState::Connected {
        client_id: 1,
        channel_id: 9,
        screen_share_supported: false,
    });
    actor.apply_self_channel(12, None, None);
    assert_eq!(
        actor.state,
        SessionState::Connected {
            client_id: 1,
            channel_id: 12,
            screen_share_supported: false,
        }
    );

    let legacy_json = r#"{"Connected":{"client_id":7,"channel_id":3}}"#;
    let decoded: SessionState = serde_json::from_str(legacy_json).unwrap();
    assert_eq!(
        decoded,
        SessionState::Connected {
            client_id: 7,
            channel_id: 3,
            screen_share_supported: false,
        }
    );
}

#[tokio::test]
async fn stream_error_code_and_tracing_events_cover_unsupported_bus_and_commands() {
    use std::collections::BTreeMap;
    use tracing::field::{Field, Visit};
    use tracing_subscriber::layer::{Context, SubscriberExt};

    assert_eq!(
        stream_error_code(&SessionError::ScreenShareUnsupported),
        "screen_share_unsupported"
    );
    assert_eq!(
        stream_error_code(&SessionError::NotConnected),
        "not_connected"
    );
    assert_eq!(
        stream_error_code(&SessionError::NotInChannel),
        "not_in_channel"
    );
    assert_eq!(stream_error_code(&SessionError::Timeout), "timeout");
    assert_eq!(
        stream_error_code(&SessionError::Stream("boom".into())),
        "stream_error"
    );
    assert_eq!(
        stream_error_code(&SessionError::Protocol("err".into())),
        "protocol_error"
    );

    #[derive(Default)]
    struct FieldCollector(BTreeMap<String, String>);

    impl Visit for FieldCollector {
        fn record_str(&mut self, field: &Field, value: &str) {
            self.0.insert(field.name().to_string(), value.to_string());
        }

        fn record_debug(&mut self, field: &Field, value: &dyn std::fmt::Debug) {
            self.0
                .insert(field.name().to_string(), format!("{value:?}"));
        }
    }

    struct CapturedEvent {
        level: tracing::Level,
        fields: BTreeMap<String, String>,
    }

    struct SessionCaptureLayer {
        events: Arc<Mutex<Vec<CapturedEvent>>>,
    }

    impl<S: tracing::Subscriber> tracing_subscriber::Layer<S> for SessionCaptureLayer {
        fn on_event(&self, event: &tracing::Event<'_>, _ctx: Context<'_, S>) {
            if event.metadata().target() != "session" {
                return;
            }
            let mut collector = FieldCollector::default();
            event.record(&mut collector);
            self.events.lock().unwrap().push(CapturedEvent {
                level: *event.metadata().level(),
                fields: collector.0,
            });
        }
    }

    run_local(async {
        let streams = FakeStreams::new();
        streams.set_supported(false);
        let mut actor = actor_with_streams(&streams);

        let captured = Arc::new(Mutex::new(Vec::new()));
        let subscriber = tracing_subscriber::registry().with(SessionCaptureLayer {
            events: Arc::clone(&captured),
        });

        tracing::subscriber::with_default(subscriber, || {
            let (tx, mut rx) = oneshot::channel();
            actor.start_screen_share("Screen".into(), true, 2_500_000, 0, tx);
            assert!(matches!(
                rx.try_recv().unwrap(),
                Err(SessionError::ScreenShareUnsupported)
            ));

            assert!(matches!(
                actor.join_stream("s1".into(), 2),
                Err(SessionError::ScreenShareUnsupported)
            ));

            for _ in 0..2 {
                actor.handle_streams_bus_event(StreamsEvent::Error(StreamError::Unsupported(
                    StreamsUnsupportedError {
                        family: tsclient_rs::ServerFamily::Ts3,
                        version: "3.13.7".into(),
                        extensions: Vec::new(),
                    },
                )));
            }
            actor.handle_streams_bus_event(StreamsEvent::Error(StreamError::NotConnected));
            actor.handle_streams_bus_event(StreamsEvent::Warning(
                tsclient_rs::stream::StreamWarning {
                    code: tsclient_rs::stream::StreamWarningCode::OfferWithoutAudio,
                    stream_id: "s-warn".into(),
                    client_id: 2,
                    message: "offer has no audio".into(),
                },
            ));

            let (cmd_tx, mut cmd_rx) = oneshot::channel();
            actor.handle_stream_command_finished(StreamCommandFinish {
                op: "send_stream_answer",
                stream_id: "s-cmd".into(),
                epoch: actor.connection_epoch,
                stream_epoch: actor.streams.stream_epoch(),
                require_matching_epoch: true,
                outcome: Err(StreamError::NotConnected),
                reply: cmd_tx,
            });
            assert!(matches!(
                cmd_rx.try_recv().unwrap(),
                Err(SessionError::NotConnected)
            ));
        });

        let events = captured.lock().unwrap();
        assert!(events.iter().any(|ev| {
            ev.level == tracing::Level::WARN
                && ev.fields.get("op").map(String::as_str) == Some("start_screen_share")
                && ev.fields.get("code").map(String::as_str) == Some("screen_share_unsupported")
        }));
        assert!(events.iter().any(|ev| {
            ev.level == tracing::Level::WARN
                && ev.fields.get("op").map(String::as_str) == Some("join_stream")
                && ev.fields.get("code").map(String::as_str) == Some("screen_share_unsupported")
        }));
        assert_eq!(
            events
                .iter()
                .filter(|ev| {
                    ev.level == tracing::Level::INFO
                        && ev.fields.get("code").map(String::as_str)
                            == Some("screen_share_unsupported")
                        && ev.fields.get("server_version").map(String::as_str) == Some("3.13.7")
                })
                .count(),
            1
        );
        assert!(events.iter().any(|ev| {
            ev.level == tracing::Level::WARN
                && ev.fields.get("code").map(String::as_str) == Some("stream_bus_error")
        }));
        assert!(events.iter().any(|ev| {
            ev.level == tracing::Level::WARN
                && ev.fields.get("code").map(String::as_str) == Some("stream_bus_warning")
                && ev.fields.get("stream_id").map(String::as_str) == Some("s-warn")
        }));
        assert!(events.iter().any(|ev| {
            ev.level == tracing::Level::WARN
                && ev.fields.get("op").map(String::as_str) == Some("send_stream_answer")
                && ev.fields.get("stream_id").map(String::as_str) == Some("s-cmd")
                && ev.fields.get("code").map(String::as_str) == Some("not_connected")
        }));
    })
    .await;
}

#[tokio::test]
async fn best_effort_leave_and_stop_emit_tracing_warn_on_non_disconnect_errors() {
    use std::collections::BTreeMap;
    use tracing::field::{Field, Visit};
    use tracing::instrument::WithSubscriber;
    use tracing_subscriber::layer::{Context, SubscriberExt};

    #[derive(Default)]
    struct FieldCollector(BTreeMap<String, String>);

    impl Visit for FieldCollector {
        fn record_str(&mut self, field: &Field, value: &str) {
            self.0.insert(field.name().to_string(), value.to_string());
        }

        fn record_debug(&mut self, field: &Field, value: &dyn std::fmt::Debug) {
            self.0
                .insert(field.name().to_string(), format!("{value:?}"));
        }
    }

    struct CapturedEvent {
        target: &'static str,
        level: tracing::Level,
        fields: BTreeMap<String, String>,
    }

    struct CaptureLayer {
        events: Arc<Mutex<Vec<CapturedEvent>>>,
    }

    impl<S: tracing::Subscriber> tracing_subscriber::Layer<S> for CaptureLayer {
        fn on_event(&self, event: &tracing::Event<'_>, _ctx: Context<'_, S>) {
            let mut collector = FieldCollector::default();
            event.record(&mut collector);
            self.events.lock().unwrap().push(CapturedEvent {
                target: event.metadata().target(),
                level: *event.metadata().level(),
                fields: collector.0,
            });
        }
    }

    let captured = Arc::new(Mutex::new(Vec::new()));
    let subscriber = tracing_subscriber::registry().with(CaptureLayer {
        events: Arc::clone(&captured),
    });

    run_local(async {
        let (events_tx, _events_rx) = broadcast::channel(16);

        let (leave_view, leave_ctrl) = fake_watched_stream("leave-err", 2, "v=0");
        leave_ctrl.set_leave_error(Some(StreamError::Client(
            tsclient_rs::Error::CommandTimeout {
                command: "leavestream".into(),
            },
        )));
        let mut closed_rx = spawn_best_effort_leave_notifying(leave_view, events_tx.clone());
        let _ = closed_rx.wait_for(|&closed| closed).await;

        let (leave_disconnected, leave_disc_ctrl) = fake_watched_stream("leave-disc", 2, "v=0");
        leave_disc_ctrl.set_leave_error(Some(StreamError::NotConnected));
        let mut disc_rx = spawn_best_effort_leave_notifying(leave_disconnected, events_tx.clone());
        let _ = disc_rx.wait_for(|&closed| closed).await;

        let (stop_stream, stop_ctrl) = fake_published_stream("stop-err");
        stop_ctrl.set_stop_error(Some(StreamError::Client(
            tsclient_rs::Error::CommandTimeout {
                command: "stopstream".into(),
            },
        )));
        spawn_best_effort_stop(stop_stream, events_tx.clone());

        let (stop_disconnected, stop_disc_ctrl) = fake_published_stream("stop-disc");
        stop_disc_ctrl.set_stop_error(Some(StreamError::NotConnected));
        spawn_best_effort_stop(stop_disconnected, events_tx);

        for _ in 0..8 {
            tokio::task::yield_now().await;
        }
    })
    .with_subscriber(subscriber)
    .await;

    let events = captured.lock().unwrap();
    let session_warns: Vec<&CapturedEvent> = events
        .iter()
        .filter(|ev| ev.target == "session" && ev.level == tracing::Level::WARN)
        .collect();
    assert!(session_warns.iter().any(|ev| {
        ev.fields.get("op").map(String::as_str) == Some("leave_stream")
            && ev.fields.get("stream_id").map(String::as_str) == Some("leave-err")
            && ev.fields.get("error").is_some_and(|s| !s.is_empty())
    }));
    assert!(session_warns.iter().any(|ev| {
        ev.fields.get("op").map(String::as_str) == Some("stop_screen_share")
            && ev.fields.get("stream_id").map(String::as_str) == Some("stop-err")
            && ev.fields.get("error").is_some_and(|s| !s.is_empty())
    }));
    assert!(!session_warns.iter().any(|ev| {
        matches!(
            ev.fields.get("stream_id").map(String::as_str),
            Some("leave-disc" | "stop-disc")
        )
    }));
}
