//! `tsclient-rs` 协议事件回调注册，将底层事件转发回 Actor 信号队列。

use super::super::*;
use super::*;

/// 每类事件只注册一个处理器：tsclient-rs 会为每个处理器、每个包 spawn 一个任务。
pub(super) fn register_handlers(
    client: &Client,
    _events: broadcast::Sender<SessionEvent>,
    signals: mpsc::UnboundedSender<SessionSignal>,
    voice: audio::engine::IncomingVoiceSender,
    epoch: u64,
    current: Arc<AtomicU64>,
) {
    use tsclient_rs::EventName;

    let channel = signals.clone();
    let live = Arc::clone(&current);
    client.on(
        EventName::TextMessage,
        Arc::new(move |event: ProtocolEvent| {
            if live.load(Ordering::Relaxed) != epoch {
                return;
            }
            if let ProtocolEvent::TextMessage(message) = event {
                let _ = channel.send(SessionSignal::TextMessage {
                    epoch,
                    message: TextMessageView {
                        seq: 0,
                        history_cursor: 0,
                        from: message.invoker_name,
                        from_uid: message.invoker_uid,
                        from_id: message.invoker_id,
                        message: crate::text_format::bbcode_to_markdown(&message.message),
                        target_mode: message.target_mode,
                        target_id: u64::from(message.target_id),
                        peer_uid: String::new(),
                        from_self: false,
                        at: now_millis(),
                    },
                });
            }
        }),
    );

    let channel = signals.clone();
    let live = Arc::clone(&current);
    client.on(
        EventName::ClientServerGroupAdded,
        Arc::new(move |event: ProtocolEvent| {
            if live.load(Ordering::Relaxed) != epoch {
                return;
            }
            if let ProtocolEvent::ClientServerGroupAdded(ev) = event {
                let _ = channel.send(SessionSignal::ClientServerGroupChanged {
                    epoch,
                    client_id: ev.client_id,
                    uid: ev.uid,
                    group_id: ev.group_id,
                    added: true,
                });
            }
        }),
    );

    let channel = signals.clone();
    let live = Arc::clone(&current);
    client.on(
        EventName::ClientServerGroupRemoved,
        Arc::new(move |event: ProtocolEvent| {
            if live.load(Ordering::Relaxed) != epoch {
                return;
            }
            if let ProtocolEvent::ClientServerGroupRemoved(ev) = event {
                let _ = channel.send(SessionSignal::ClientServerGroupChanged {
                    epoch,
                    client_id: ev.client_id,
                    uid: ev.uid,
                    group_id: ev.group_id,
                    added: false,
                });
            }
        }),
    );

    let channel = signals.clone();
    let live = Arc::clone(&current);
    client.on(
        EventName::ClientChannelGroupChanged,
        Arc::new(move |event: ProtocolEvent| {
            if live.load(Ordering::Relaxed) != epoch {
                return;
            }
            if let ProtocolEvent::ClientChannelGroupChanged(ev) = event {
                let _ = channel.send(SessionSignal::ClientChannelGroupChanged {
                    epoch,
                    client_id: ev.client_id,
                    channel_id: ev.channel_id,
                    channel_group_id: ev.channel_group_id,
                    inherited_channel_id: ev.channel_group_inherited_channel_id,
                });
            }
        }),
    );

    let channel = signals.clone();
    let live = Arc::clone(&current);
    client.on(
        EventName::Poked,
        Arc::new(move |event: ProtocolEvent| {
            if live.load(Ordering::Relaxed) != epoch {
                return;
            }
            if let ProtocolEvent::Poked(poke) = event {
                let _ = channel.send(SessionSignal::Poked {
                    epoch,
                    from: poke.invoker_name,
                    message: poke.message,
                });
            }
        }),
    );

    let channel = signals.clone();
    let live = Arc::clone(&current);
    client.on(
        EventName::ClientEnter,
        Arc::new(move |event: ProtocolEvent| {
            if live.load(Ordering::Relaxed) != epoch {
                return;
            }
            if let ProtocolEvent::ClientEnter(ev) = event {
                let avatar_hash = ev.client.avatar_hash.clone();
                let _ = channel.send(SessionSignal::ClientJoined {
                    epoch,
                    client: Box::new(ClientView::from(ev.client)),
                    avatar_hash,
                });
            }
        }),
    );

    let channel = signals.clone();
    let live = Arc::clone(&current);
    client.on(
        EventName::PluginCommand,
        Arc::new(move |event: ProtocolEvent| {
            if live.load(Ordering::Relaxed) != epoch {
                return;
            }
            if let ProtocolEvent::PluginCommand(event) = event {
                let _ = channel.send(SessionSignal::PluginCommand { epoch, event });
            }
        }),
    );

    let left = signals.clone();
    let live = Arc::clone(&current);
    client.on(
        EventName::ClientLeave,
        Arc::new(move |event: ProtocolEvent| {
            if live.load(Ordering::Relaxed) != epoch {
                return;
            }
            if let ProtocolEvent::ClientLeave(ev) = event {
                let previous_is_server_query = ev
                    .previous
                    .as_ref()
                    .map(|prev| snapshot::is_server_query_type(prev.r#type));
                let _ = left.send(SessionSignal::ClientLeft {
                    epoch,
                    id: ev.id,
                    previous_is_server_query,
                });
            }
        }),
    );

    let updated = signals.clone();
    let live = Arc::clone(&current);
    client.on(
        EventName::ClientUpdated,
        Arc::new(move |event: ProtocolEvent| {
            if live.load(Ordering::Relaxed) != epoch {
                return;
            }
            if let ProtocolEvent::ClientUpdated(ev) = event {
                let _ = updated.send(SessionSignal::ClientUpdated { epoch, event: ev });
            }
        }),
    );

    let moved = signals.clone();
    let live = Arc::clone(&current);
    client.on(
        EventName::ClientMoved,
        Arc::new(move |event: ProtocolEvent| {
            if live.load(Ordering::Relaxed) != epoch {
                return;
            }
            if let ProtocolEvent::ClientMoved(info) = event {
                let _ = moved.send(SessionSignal::ClientMoved {
                    epoch,
                    id: info.id,
                    channel_id: info.target_channel_id,
                });
            }
        }),
    );

    let channel = signals.clone();
    let live = Arc::clone(&current);
    client.on(
        EventName::ViewReady,
        Arc::new(move |event: ProtocolEvent| {
            if live.load(Ordering::Relaxed) != epoch {
                return;
            }
            if let ProtocolEvent::ViewReady(ev) = event {
                let _ = channel.send(SessionSignal::ViewUpdated {
                    epoch,
                    revision: ev.revision,
                });
            }
        }),
    );

    let channel = signals.clone();
    let live = Arc::clone(&current);
    client.on(
        EventName::ViewChanged,
        Arc::new(move |event: ProtocolEvent| {
            if live.load(Ordering::Relaxed) != epoch {
                return;
            }
            if let ProtocolEvent::ViewChanged(ev) = event {
                let _ = channel.send(SessionSignal::ViewUpdated {
                    epoch,
                    revision: ev.revision,
                });
            }
        }),
    );

    let channel = signals.clone();
    let live = Arc::clone(&current);
    client.on(
        EventName::ChannelUnsubscribed,
        Arc::new(move |event: ProtocolEvent| {
            if live.load(Ordering::Relaxed) != epoch {
                return;
            }
            if let ProtocolEvent::ChannelUnsubscribed(ev) = event {
                let _ = channel.send(SessionSignal::ChannelUnsubscribed {
                    epoch,
                    channel_id: ev.channel_id,
                });
            }
        }),
    );

    let channel = signals.clone();
    let live = Arc::clone(&current);
    let view = client.view();
    client.on(
        EventName::ServerEdited,
        Arc::new(move |event: ProtocolEvent| {
            if live.load(Ordering::Relaxed) != epoch {
                return;
            }
            if let ProtocolEvent::ServerEdited(ev) = event
                && ev.changes.contains_key("virtualserver_icon_id")
            {
                let _ = channel.send(SessionSignal::ServerInfoUpdated {
                    epoch,
                    icon_id: view.server().icon_id,
                });
            }
        }),
    );

    let live = Arc::clone(&current);
    client.on(
        EventName::Connected,
        Arc::new(move |event: ProtocolEvent| {
            if live.load(Ordering::Relaxed) != epoch {
                return;
            }
            if let ProtocolEvent::Connected(ev) = event {
                tracing::info!(
                    target: "session",
                    reconnected = ev.reconnected,
                    "protocol connected"
                );
            }
        }),
    );

    let channel = signals.clone();
    let live = Arc::clone(&current);
    client.on(
        EventName::Disconnected,
        Arc::new(move |event: ProtocolEvent| {
            if live.load(Ordering::Relaxed) != epoch {
                return;
            }
            if let ProtocolEvent::Disconnected(ev) = event {
                let removed = match &ev.error {
                    Some(tsclient_rs::Error::Removed(removed)) => Some(removed.clone()),
                    _ => None,
                };
                let banned_connect = ev.error.as_ref().and_then(classify_connect_ban);
                let should_retry = ev.error.as_ref().is_none_or(should_retry_connect_error);
                tracing::info!(
                    target: "session",
                    will_reconnect = ev.will_reconnect,
                    should_retry,
                    "protocol disconnected"
                );
                let message = ev
                    .error
                    .as_ref()
                    .map(format_protocol_error_for_log)
                    .unwrap_or_else(|| "connection closed".to_string());
                let _ = channel.send(SessionSignal::Disconnected {
                    epoch,
                    message,
                    removed,
                    banned_connect,
                    should_retry,
                });
            }
        }),
    );

    let channel = signals.clone();
    let live = Arc::clone(&current);
    client.on(
        EventName::Kicked,
        Arc::new(move |event: ProtocolEvent| {
            if live.load(Ordering::Relaxed) != epoch {
                return;
            }
            if let ProtocolEvent::Kicked(ev) = event {
                let _ = channel.send(SessionSignal::Kicked { epoch, event: ev });
            }
        }),
    );

    let channel = signals.clone();
    let live = Arc::clone(&current);
    client.on(
        EventName::ChannelCreated,
        Arc::new(move |event: ProtocolEvent| {
            if live.load(Ordering::Relaxed) != epoch {
                return;
            }
            if let ProtocolEvent::ChannelCreated(ev) = event {
                let _ = channel.send(SessionSignal::ChannelCreated { epoch, event: ev });
            }
        }),
    );

    let channel = signals.clone();
    let live = Arc::clone(&current);
    client.on(
        EventName::ChannelEdited,
        Arc::new(move |event: ProtocolEvent| {
            if live.load(Ordering::Relaxed) != epoch {
                return;
            }
            if let ProtocolEvent::ChannelEdited(ev) = event {
                let _ = channel.send(SessionSignal::ChannelEdited { epoch, event: ev });
            }
        }),
    );

    let channel = signals.clone();
    let live = Arc::clone(&current);
    client.on(
        EventName::ChannelMoved,
        Arc::new(move |event: ProtocolEvent| {
            if live.load(Ordering::Relaxed) != epoch {
                return;
            }
            if let ProtocolEvent::ChannelMoved(ev) = event {
                let _ = channel.send(SessionSignal::ChannelMoved { epoch, event: ev });
            }
        }),
    );

    let channel = signals.clone();
    let live = Arc::clone(&current);
    client.on(
        EventName::ChannelDeleted,
        Arc::new(move |event: ProtocolEvent| {
            if live.load(Ordering::Relaxed) != epoch {
                return;
            }
            if let ProtocolEvent::ChannelDeleted(ev) = event {
                let _ = channel.send(SessionSignal::ChannelDeleted { epoch, event: ev });
            }
        }),
    );

    let channel = signals.clone();
    let live = Arc::clone(&current);
    client.on(
        EventName::ChannelDescriptionChanged,
        Arc::new(move |event: ProtocolEvent| {
            if live.load(Ordering::Relaxed) != epoch {
                return;
            }
            if let ProtocolEvent::ChannelDescriptionChanged(ev) = event {
                let _ = channel.send(SessionSignal::ChannelDescriptionChanged {
                    epoch,
                    channel_id: ev.channel_id,
                });
            }
        }),
    );

    let channel = signals.clone();
    let live = Arc::clone(&current);
    client.on(
        EventName::ChannelPasswordChanged,
        Arc::new(move |event: ProtocolEvent| {
            if live.load(Ordering::Relaxed) != epoch {
                return;
            }
            if let ProtocolEvent::ChannelPasswordChanged(ev) = event {
                let _ = channel.send(SessionSignal::ChannelPasswordChanged {
                    epoch,
                    channel_id: ev.channel_id,
                });
            }
        }),
    );

    let channel = signals.clone();
    let live = Arc::clone(&current);
    client.on(
        EventName::ClientChatComposing,
        Arc::new(move |event: ProtocolEvent| {
            if live.load(Ordering::Relaxed) != epoch {
                return;
            }
            if let ProtocolEvent::ClientChatComposing(ev) = event {
                let _ = channel.send(SessionSignal::ClientChatComposing {
                    epoch,
                    client_id: ev.client_id,
                    uid: ev.uid,
                });
            }
        }),
    );

    let channel = signals.clone();
    let live = Arc::clone(&current);
    client.on(
        EventName::ClientChatClosed,
        Arc::new(move |event: ProtocolEvent| {
            if live.load(Ordering::Relaxed) != epoch {
                return;
            }
            if let ProtocolEvent::ClientChatClosed(ev) = event {
                let _ = channel.send(SessionSignal::ClientChatClosed {
                    epoch,
                    client_id: ev.client_id,
                });
            }
        }),
    );

    let channel = signals;
    let live = Arc::clone(&current);
    client.on(
        EventName::Notification,
        Arc::new(move |event: ProtocolEvent| {
            if live.load(Ordering::Relaxed) != epoch {
                return;
            }
            if let ProtocolEvent::Notification(ev) = event {
                if ev.name == "notifyconnectioninfo" {
                    let _ = channel.send(SessionSignal::ConnectionInfo {
                        epoch,
                        items: vec![ev.params],
                    });
                } else if ev.name == "notifyclientneededpermissions" {
                    let _ = channel.send(SessionSignal::OwnPermissionUpdated {
                        epoch,
                        params: ev.params,
                    });
                }
            }
        }),
    );

    let latest_voice_session = Arc::new(AtomicU64::new(0));
    client.on(
        EventName::VoiceData,
        Arc::new(move |event: ProtocolEvent| {
            if current.load(Ordering::Relaxed) != epoch {
                return;
            }
            if let ProtocolEvent::VoiceData(data) = event {
                if !accept_voice_session(&latest_voice_session, data.session) {
                    return;
                }
                let is_end_of_stream = data.data.is_empty();
                voice.send(VoiceFrame {
                    client_id: data.client_id,
                    codec: data.codec,
                    seq: data.seq,
                    received_at: data.received_at,
                    is_end_of_stream,
                    data: data.data.to_vec(),
                });
            }
        }),
    );
}
