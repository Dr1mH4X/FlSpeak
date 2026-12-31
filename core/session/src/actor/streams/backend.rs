//! `tsclient_rs::stream` 协议后端抽象与类型擦除句柄。

use std::future::Future;
use std::pin::Pin;
use std::sync::Arc;

use tokio::sync::mpsc;
use tokio::task::JoinHandle;
use tsclient_rs::Unsubscribe;
use tsclient_rs::stream::{
    IceCandidate, JoinRequest, JoinRequestEvent, JoinRequestEventName, JoinRequestState, PeerEvent,
    PeerEventName, PublishOptions, PublishedStream, PublishedStreamEvent, PublishedStreamEventName,
    StreamError, StreamInfo, Streams, StreamsEvent, StreamsEventName, ViewerPeer, WatchOptions,
};

pub(super) struct PumpGuard(pub(super) JoinHandle<()>);

impl Drop for PumpGuard {
    fn drop(&mut self) {
        self.0.abort();
    }
}

pub(super) trait StreamEventSource<E> {
    fn recv(&mut self) -> Pin<Box<dyn Future<Output = Option<E>> + '_>>;
}

struct ChannelEventSource<E> {
    rx: mpsc::UnboundedReceiver<E>,
    subs: Vec<Unsubscribe>,
}

impl<E> Drop for ChannelEventSource<E> {
    fn drop(&mut self) {
        for sub in &self.subs {
            sub.unsubscribe();
        }
    }
}

impl<E> StreamEventSource<E> for ChannelEventSource<E> {
    fn recv(&mut self) -> Pin<Box<dyn Future<Output = Option<E>> + '_>> {
        Box::pin(async move { self.rx.recv().await })
    }
}

pub(super) trait StreamSessionBackend: Send + Sync {
    fn supported(&self) -> bool;
    fn list(&self) -> Vec<StreamInfo>;
    fn get(&self, id: &str) -> Option<StreamInfo>;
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

pub(super) struct TsStreams(pub(super) Streams);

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

    fn subscribe(&self) -> Box<dyn StreamEventSource<StreamsEvent>> {
        let (tx, rx) = mpsc::unbounded_channel();
        let names = [
            StreamsEventName::Started,
            StreamsEventName::Updated,
            StreamsEventName::Stopped,
            StreamsEventName::ViewerJoined,
            StreamsEventName::ViewerLeft,
            StreamsEventName::Error,
            StreamsEventName::Warning,
        ];
        let subs = names
            .into_iter()
            .map(|name| {
                let tx = tx.clone();
                self.0.on(name, move |event| {
                    let _ = tx.send(event);
                })
            })
            .collect();
        Box::new(ChannelEventSource { rx, subs })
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

pub(super) trait PublishedStreamBackend: Send + Sync {
    fn id(&self) -> &str;
    fn subscribe(&self) -> Box<dyn StreamEventSource<PublishedEvent>>;
    fn stop<'a>(
        &'a self,
        reason: u32,
    ) -> Pin<Box<dyn Future<Output = Result<(), StreamError>> + 'a>>;
}

struct TsPublishedStream(PublishedStream);

impl PublishedStreamBackend for TsPublishedStream {
    fn id(&self) -> &str {
        self.0.id()
    }

    fn subscribe(&self) -> Box<dyn StreamEventSource<PublishedEvent>> {
        let (tx, rx) = mpsc::unbounded_channel();
        let subs = [
            PublishedStreamEventName::Request,
            PublishedStreamEventName::Ended,
        ]
        .into_iter()
        .map(|name| {
            let tx = tx.clone();
            self.0.on(name, move |event| {
                let mapped = match event {
                    PublishedStreamEvent::Request(request) => PublishedEvent::Request(
                        JoinRequestHandle::new(Arc::new(TsJoinRequest(request))),
                    ),
                    PublishedStreamEvent::Ended(_) => PublishedEvent::Ended,
                };
                let _ = tx.send(mapped);
            })
        })
        .collect();
        Box::new(ChannelEventSource { rx, subs })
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
    pub(super) fn new(backend: Arc<dyn PublishedStreamBackend>) -> Self {
        Self(backend)
    }

    pub(super) fn id(&self) -> &str {
        self.0.id()
    }

    pub(super) fn subscribe(&self) -> Box<dyn StreamEventSource<PublishedEvent>> {
        self.0.subscribe()
    }

    pub(super) async fn stop(&self, reason: u32) -> Result<(), StreamError> {
        self.0.stop(reason).await
    }
}

pub(super) trait ViewerPeerBackend: Send + Sync {
    fn stream_id(&self) -> &str;
    fn closed(&self) -> bool;
    fn subscribe(&self) -> Box<dyn StreamEventSource<PeerEvent>>;
    fn send_candidate<'a>(
        &'a self,
        candidate: &'a IceCandidate,
    ) -> Pin<Box<dyn Future<Output = Result<(), StreamError>> + 'a>>;
    fn close<'a>(&'a self) -> Pin<Box<dyn Future<Output = Result<(), StreamError>> + 'a>>;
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
        let (tx, rx) = mpsc::unbounded_channel();
        let subs = [
            PeerEventName::Offer,
            PeerEventName::Answer,
            PeerEventName::Candidate,
            PeerEventName::Signal,
            PeerEventName::Closed,
        ]
        .into_iter()
        .map(|name| {
            let tx = tx.clone();
            self.0.on(name, move |event| {
                let _ = tx.send(event);
            })
        })
        .collect();
        Box::new(ChannelEventSource { rx, subs })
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
    pub(super) fn new(backend: Arc<dyn ViewerPeerBackend>) -> Self {
        Self(backend)
    }

    pub(super) fn stream_id(&self) -> &str {
        self.0.stream_id()
    }

    pub(crate) fn closed(&self) -> bool {
        self.0.closed()
    }

    pub(super) fn subscribe(&self) -> Box<dyn StreamEventSource<PeerEvent>> {
        self.0.subscribe()
    }

    pub(super) async fn send_candidate(&self, candidate: &IceCandidate) -> Result<(), StreamError> {
        self.0.send_candidate(candidate).await
    }

    pub(super) async fn close(&self) -> Result<(), StreamError> {
        self.0.close().await
    }
}

pub(super) trait JoinRequestBackend: Send + Sync {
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
        let (tx, rx) = mpsc::unbounded_channel();
        let sub = self.0.on(JoinRequestEventName::Closed, move |event| {
            let _ = tx.send(event);
        });
        Box::new(ChannelEventSource {
            rx,
            subs: vec![sub],
        })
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
    pub(super) fn new(backend: Arc<dyn JoinRequestBackend>) -> Self {
        Self(backend)
    }

    pub(super) fn viewer_client_id(&self) -> i32 {
        self.0.viewer_client_id()
    }

    pub(super) fn state(&self) -> JoinRequestState {
        self.0.state()
    }

    pub(super) fn subscribe(&self) -> Box<dyn StreamEventSource<JoinRequestEvent>> {
        self.0.subscribe()
    }

    pub(super) async fn accept(
        &self,
        offer: &str,
        message: &str,
    ) -> Result<ViewerPeerHandle, StreamError> {
        self.0.accept(offer, message).await
    }

    pub(super) async fn deny(&self, reason: &str) -> Result<(), StreamError> {
        self.0.deny(reason).await
    }
}

pub(super) trait WatchedStreamBackend: Send + Sync {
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
        let (tx, rx) = mpsc::unbounded_channel();
        let subs = [
            PeerEventName::Offer,
            PeerEventName::Answer,
            PeerEventName::Candidate,
            PeerEventName::Signal,
            PeerEventName::Closed,
        ]
        .into_iter()
        .map(|name| {
            let tx = tx.clone();
            self.0.on(name, move |event| {
                let _ = tx.send(event);
            })
        })
        .collect();
        Box::new(ChannelEventSource { rx, subs })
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
    pub(super) fn new(backend: Arc<dyn WatchedStreamBackend>) -> Self {
        Self(backend)
    }

    pub(super) fn stream_id(&self) -> &str {
        self.0.stream_id()
    }

    pub(super) fn client_id(&self) -> i32 {
        self.0.client_id()
    }

    pub(super) fn offer(&self) -> &str {
        self.0.offer()
    }

    pub(crate) fn closed(&self) -> bool {
        self.0.closed()
    }

    pub(super) fn subscribe(&self) -> Box<dyn StreamEventSource<PeerEvent>> {
        self.0.subscribe()
    }

    pub(super) async fn answer(&self, sdp: &str) -> Result<(), StreamError> {
        self.0.answer(sdp).await
    }

    pub(super) async fn send_candidate(&self, candidate: &IceCandidate) -> Result<(), StreamError> {
        self.0.send_candidate(candidate).await
    }

    pub(crate) async fn leave(&self) -> Result<(), StreamError> {
        self.0.leave().await
    }
}
