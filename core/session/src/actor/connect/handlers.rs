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
    let channel = signals.clone();
    let live = Arc::clone(&current);
    client.on_text_message(Arc::new(move |event: ProtocolEvent| {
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
                    target_id: message.target_id,
                    peer_uid: String::new(),
                    from_self: false,
                    at: now_millis(),
                },
            });
        }
    }));

    let channel = signals.clone();
    let live = Arc::clone(&current);
    client.on_own_permissions_changed(Arc::new(move |_| {
        if live.load(Ordering::Relaxed) == epoch {
            let _ = channel.send(SessionSignal::AccessChanged { epoch });
        }
    }));

    let channel = signals.clone();
    let live = Arc::clone(&current);
    client.on_poked(Arc::new(move |event: ProtocolEvent| {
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
    }));

    let channel = signals.clone();
    let live = Arc::clone(&current);
    client.on_client_enter(Arc::new(move |event: ProtocolEvent| {
        if live.load(Ordering::Relaxed) != epoch {
            return;
        }
        if let ProtocolEvent::ClientEnter(ev) = event {
            let avatar_hash = ev.client.avatar_hash.clone();
            let _ = channel.send(SessionSignal::ClientJoined {
                epoch,
                client: ClientView::from(ev.client),
                avatar_hash,
            });
        }
    }));

    let channel = signals.clone();
    let live = Arc::clone(&current);
    client.on_plugin_command(Arc::new(move |event: ProtocolEvent| {
        if live.load(Ordering::Relaxed) != epoch {
            return;
        }
        if let ProtocolEvent::PluginCommand(event) = event {
            let _ = channel.send(SessionSignal::PluginCommand { epoch, event });
        }
    }));

    let left = signals.clone();
    let live = Arc::clone(&current);
    client.on_client_leave(Arc::new(move |event: ProtocolEvent| {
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
    }));

    let updated = signals.clone();
    let live = Arc::clone(&current);
    client.on_client_updated(Arc::new(move |event: ProtocolEvent| {
        if live.load(Ordering::Relaxed) != epoch {
            return;
        }
        if let ProtocolEvent::ClientUpdated(ev) = event {
            let _ = updated.send(SessionSignal::ClientUpdated { epoch, event: ev });
        }
    }));

    let moved = signals.clone();
    let live = Arc::clone(&current);
    client.on_client_moved(Arc::new(move |event: ProtocolEvent| {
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
    }));

    let channel = signals.clone();
    let live = Arc::clone(&current);
    client.on_view_ready(Arc::new(move |event: ProtocolEvent| {
        if live.load(Ordering::Relaxed) != epoch {
            return;
        }
        if let ProtocolEvent::ViewReady(ev) = event {
            let _ = channel.send(SessionSignal::ViewUpdated {
                epoch,
                revision: ev.revision,
            });
        }
    }));

    let channel = signals.clone();
    let live = Arc::clone(&current);
    client.on_view_changed(Arc::new(move |event: ProtocolEvent| {
        if live.load(Ordering::Relaxed) != epoch {
            return;
        }
        if let ProtocolEvent::ViewChanged(ev) = event {
            let _ = channel.send(SessionSignal::ViewUpdated {
                epoch,
                revision: ev.revision,
            });
        }
    }));

    let channel = signals.clone();
    let live = Arc::clone(&current);
    client.on_channel_unsubscribed(Arc::new(move |event: ProtocolEvent| {
        if live.load(Ordering::Relaxed) != epoch {
            return;
        }
        if let ProtocolEvent::ChannelUnsubscribed(ev) = event {
            let _ = channel.send(SessionSignal::ChannelUnsubscribed {
                epoch,
                channel_id: ev.channel_id,
            });
        }
    }));

    let channel = signals.clone();
    let live = Arc::clone(&current);
    client.on_server_info_updated(Arc::new(move |event: ProtocolEvent| {
        if live.load(Ordering::Relaxed) != epoch {
            return;
        }
        if let ProtocolEvent::ServerInfoUpdated(info) = event {
            let _ = channel.send(SessionSignal::ServerInfoUpdated {
                epoch,
                icon_id: info.icon_id,
            });
        }
    }));

    let live = Arc::clone(&current);
    client.on_connected(Arc::new(move |event: ProtocolEvent| {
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
    }));

    let channel = signals.clone();
    let live = Arc::clone(&current);
    client.on_disconnected(Arc::new(move |event: ProtocolEvent| {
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
    }));

    let channel = signals.clone();
    let live = Arc::clone(&current);
    client.on_kicked(Arc::new(move |event: ProtocolEvent| {
        if live.load(Ordering::Relaxed) != epoch {
            return;
        }
        if let ProtocolEvent::Kicked(ev) = event {
            let _ = channel.send(SessionSignal::Kicked { epoch, event: ev });
        }
    }));

    let channel = signals.clone();
    let live = Arc::clone(&current);
    client.on_channel_created(Arc::new(move |event: ProtocolEvent| {
        if live.load(Ordering::Relaxed) != epoch {
            return;
        }
        if let ProtocolEvent::ChannelCreated(ev) = event {
            let _ = channel.send(SessionSignal::ChannelCreated { epoch, event: ev });
        }
    }));

    let channel = signals.clone();
    let live = Arc::clone(&current);
    client.on_channel_edited(Arc::new(move |event: ProtocolEvent| {
        if live.load(Ordering::Relaxed) != epoch {
            return;
        }
        if let ProtocolEvent::ChannelEdited(ev) = event {
            let _ = channel.send(SessionSignal::ChannelEdited { epoch, event: ev });
        }
    }));

    let channel = signals.clone();
    let live = Arc::clone(&current);
    client.on_channel_moved(Arc::new(move |event: ProtocolEvent| {
        if live.load(Ordering::Relaxed) != epoch {
            return;
        }
        if let ProtocolEvent::ChannelMoved(ev) = event {
            let _ = channel.send(SessionSignal::ChannelMoved { epoch, event: ev });
        }
    }));

    let channel = signals.clone();
    let live = Arc::clone(&current);
    client.on_channel_deleted(Arc::new(move |event: ProtocolEvent| {
        if live.load(Ordering::Relaxed) != epoch {
            return;
        }
        if let ProtocolEvent::ChannelDeleted(ev) = event {
            let _ = channel.send(SessionSignal::ChannelDeleted { epoch, event: ev });
        }
    }));

    let channel = signals.clone();
    let live = Arc::clone(&current);
    client.on_channel_description_changed(Arc::new(move |event: ProtocolEvent| {
        if live.load(Ordering::Relaxed) != epoch {
            return;
        }
        if let ProtocolEvent::ChannelDescriptionChanged(ev) = event {
            let _ = channel.send(SessionSignal::ChannelDescriptionChanged {
                epoch,
                channel_id: ev.channel_id,
            });
        }
    }));

    let channel = signals.clone();
    let live = Arc::clone(&current);
    client.on_channel_password_changed(Arc::new(move |event: ProtocolEvent| {
        if live.load(Ordering::Relaxed) != epoch {
            return;
        }
        if let ProtocolEvent::ChannelPasswordChanged(ev) = event {
            let _ = channel.send(SessionSignal::ChannelPasswordChanged {
                epoch,
                channel_id: ev.channel_id,
            });
        }
    }));

    let channel = signals.clone();
    let live = Arc::clone(&current);
    client.on_client_chat_composing(Arc::new(move |event: ProtocolEvent| {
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
    }));

    let channel = signals.clone();
    let live = Arc::clone(&current);
    client.on_client_chat_closed(Arc::new(move |event: ProtocolEvent| {
        if live.load(Ordering::Relaxed) != epoch {
            return;
        }
        if let ProtocolEvent::ClientChatClosed(ev) = event {
            let _ = channel.send(SessionSignal::ClientChatClosed {
                epoch,
                client_id: ev.client_id,
            });
        }
    }));

    let channel = signals;
    let live = Arc::clone(&current);
    client.on_raw_notification(Arc::new(move |event: ProtocolEvent| {
        if live.load(Ordering::Relaxed) != epoch {
            return;
        }
        if let ProtocolEvent::RawNotification { name, items } = event
            && name == "notifyconnectioninfo"
        {
            let _ = channel.send(SessionSignal::ConnectionInfo { epoch, items });
        }
    }));

    let latest_voice_session = Arc::new(AtomicU64::new(0));
    client.on_voice_data(Arc::new(move |event: ProtocolEvent| {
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
    }));
}
