use super::*;

/// ServerQuery 单行消息上限。
#[allow(dead_code)]
const MAX_TEXT_MESSAGE_BYTES: usize = 8192;

pub(super) const DM_TYPING_TIMEOUT: Duration = Duration::from_secs(6);
pub(super) const DM_TYPING_SWEEP_INTERVAL: Duration = Duration::from_secs(1);

struct TypingEntry {
    uid: String,
    expires_at: Instant,
}

/// 私聊“对方正在输入”状态表，严格以 `client_id` 为主键，避免同 UID 多开或重连换 `clid` 时互相覆盖误清。
#[derive(Default)]
pub(super) struct DmTypingState {
    entries: HashMap<i32, TypingEntry>,
}

impl DmTypingState {
    pub(super) fn is_empty(&self) -> bool {
        self.entries.is_empty()
    }

    pub(super) fn shrink_idle(&mut self) {
        if self.entries.is_empty() {
            self.entries.shrink_to_fit();
        }
    }

    pub(super) fn active_peers(&self) -> Vec<crate::TypingPeerView> {
        let mut peers: Vec<crate::TypingPeerView> = self
            .entries
            .iter()
            .map(|(&client_id, entry)| crate::TypingPeerView {
                client_id,
                uid: entry.uid.clone(),
            })
            .collect();
        peers.sort_by_key(|peer| peer.client_id);
        peers
    }

    pub(super) fn active_peers_at(&self, now: Instant) -> Vec<crate::TypingPeerView> {
        let mut peers: Vec<crate::TypingPeerView> = self
            .entries
            .iter()
            .filter(|(_, entry)| entry.expires_at > now)
            .map(|(&client_id, entry)| crate::TypingPeerView {
                client_id,
                uid: entry.uid.clone(),
            })
            .collect();
        peers.sort_by_key(|peer| peer.client_id);
        peers
    }

    pub(super) fn on_composing(&mut self, client_id: i32, uid: String, now: Instant) -> bool {
        let expires_at = now + DM_TYPING_TIMEOUT;
        match self.entries.get_mut(&client_id) {
            Some(entry) => {
                entry.expires_at = expires_at;
                if !uid.is_empty() && entry.uid != uid {
                    entry.uid = uid;
                    true
                } else {
                    false
                }
            }
            None => {
                self.entries
                    .insert(client_id, TypingEntry { uid, expires_at });
                true
            }
        }
    }

    pub(super) fn on_stopped(&mut self, client_id: i32) -> bool {
        self.entries.remove(&client_id).is_some()
    }

    pub(super) fn prune_expired(&mut self, now: Instant) -> bool {
        let before = self.entries.len();
        self.entries.retain(|_, entry| entry.expires_at > now);
        self.entries.len() != before
    }

    pub(super) fn clear(&mut self) -> bool {
        let had_any = !self.entries.is_empty();
        self.entries.clear();
        self.entries.shrink_to_fit();
        had_any
    }
}

impl Actor {
    pub(super) async fn send_chat_composing(&self, client_id: i32) -> Result<(), SessionError> {
        if client_id <= 0 || self.self_client_id == Some(client_id) {
            return Ok(());
        }
        let Some(client) = self.client.clone() else {
            return Ok(());
        };
        if let Err(err) = tsclient_rs::send_chat_composing(&*client, client_id, None).await {
            tracing::debug!(
                target: "session",
                client_id,
                error = %err,
                "failed to send clientchatcomposing"
            );
        }
        Ok(())
    }

    pub(super) async fn close_private_chat(&self, client_id: i32) -> Result<(), SessionError> {
        if client_id <= 0 || self.self_client_id == Some(client_id) {
            return Ok(());
        }
        let Some(client) = self.client.clone() else {
            return Ok(());
        };
        if let Err(err) = tsclient_rs::close_private_chat(&*client, client_id, None).await {
            tracing::debug!(
                target: "session",
                client_id,
                error = %err,
                "failed to send clientchatclosed"
            );
        }
        Ok(())
    }

    pub(super) fn handle_client_chat_composing(
        &mut self,
        client_id: i32,
        uid: String,
        now: Instant,
    ) {
        if client_id <= 0 || self.self_client_id == Some(client_id) {
            return;
        }
        let resolved_uid = if uid.is_empty() {
            self.directory
                .find_non_empty_client_uid(client_id)
                .unwrap_or_default()
        } else {
            uid
        };
        if self.dm_typing.on_composing(client_id, resolved_uid, now) {
            self.emit_typing(self.dm_typing.active_peers());
        }
    }

    pub(super) fn clear_dm_typing_peer(&mut self, client_id: i32) {
        if self.dm_typing.on_stopped(client_id) {
            self.emit_typing(self.dm_typing.active_peers());
        }
    }

    pub(super) fn sweep_expired_dm_typing(&mut self, now: Instant) {
        if !self.dm_typing.is_empty() && self.dm_typing.prune_expired(now) {
            self.emit_typing(self.dm_typing.active_peers());
        }
    }

    pub(super) fn clear_dm_typing(&mut self) {
        if self.dm_typing.clear() {
            self.emit_typing(Vec::new());
        }
    }
    pub(super) async fn send_text(
        &mut self,
        target_mode: i32,
        target_id: u64,
        message: String,
    ) -> Result<(), SessionError> {
        let client = self.connected().inspect_err(|err| {
            tracing::warn!(
                target: "session",
                target_mode,
                target_id,
                code = command_error_code(err),
                "failed to send text message: not connected"
            );
        })?;
        // 将 Markdown 转换为安全 BBCode，并在 Block 级别按转义后预算完成分片，
        // 杜绝 BBCode 标签跨包断开和 ServerQuery 转义膨胀导致的截断。
        let packets = crate::text_format::markdown_to_bbcode_packets(&message, 1024);
        let total = packets.len();
        for (chunk_idx, chunk) in packets.into_iter().enumerate() {
            let send_result = match target_mode {
                1 => {
                    let clid = i32::try_from(target_id).map_err(|_| {
                        SessionError::Protocol(format!("invalid client target id: {target_id}"))
                    })?;
                    tsclient_rs::send_private_message(&*client, clid, &chunk, None).await
                }
                2 => tsclient_rs::send_channel_message(&*client, &chunk, None).await,
                3 => tsclient_rs::send_server_message(&*client, &chunk, None).await,
                _ => {
                    return Err(SessionError::Protocol(format!(
                        "unsupported text target mode: {target_mode}"
                    )));
                }
            };
            send_result.map_err(|err| {
                if super::transfers::is_ts_flood_error(&err) {
                    self.media.pacer.on_flood_524(tokio::time::Instant::now());
                }
                // 只记分片位置与错误码，绝不记录消息正文。
                tracing::warn!(
                    target: "session",
                    target_mode,
                    target_id,
                    chunk_idx,
                    total,
                    code = tsclient_error_code(&err),
                    error = %err,
                    "failed to send text message"
                );
                protocol_error(err)
            })?;
        }
        Ok(())
    }

    pub(super) async fn poke_client(
        &self,
        client_id: i32,
        message: &str,
    ) -> Result<(), SessionError> {
        let client = self.connected().inspect_err(|err| {
            tracing::warn!(
                target: "session",
                client_id,
                code = command_error_code(err),
                "failed to poke client: not connected"
            );
        })?;
        match tsclient_rs::poke_client(&*client, client_id, message, None).await {
            Ok(()) => {
                // 只记目标与正文长度，绝不记录戳一戳正文。
                tracing::info!(
                    target: "session",
                    client_id,
                    message_len = message.len(),
                    "sent poke"
                );
                Ok(())
            }
            Err(err) => {
                tracing::warn!(
                    target: "session",
                    client_id,
                    code = tsclient_error_code(&err),
                    error = %err,
                    "failed to poke client"
                );
                Err(protocol_error(err))
            }
        }
    }

    pub(super) async fn move_to_channel(
        &mut self,
        client_id: i32,
        channel_id: u64,
        password: Option<String>,
    ) -> Result<(), SessionError> {
        let client = self.connected().inspect_err(|err| {
            tracing::warn!(
                target: "session",
                client_id,
                to_channel_id = channel_id,
                code = command_error_code(err),
                "failed to move client: not connected"
            );
        })?;
        let from_channel_id = if self.self_client_id == Some(client_id) {
            self.self_channel_id
        } else {
            self.directory
                .known_client_row(client_id)
                .map(|row| row.channel_id)
                .unwrap_or_default()
        };
        let is_self = self.self_client_id == Some(client_id);
        match tsclient_rs::move_client(
            &*client,
            client_id,
            channel_id,
            &tsclient_rs::ClientMoveOptions { password },
            None,
        )
        .await
        {
            Ok(()) => {
                tracing::info!(
                    target: "session",
                    client_id,
                    is_self,
                    from_channel_id,
                    to_channel_id = channel_id,
                    "moved client to channel"
                );
                Ok(())
            }
            Err(err) => {
                if super::transfers::is_ts_flood_error(&err) {
                    self.media.pacer.on_flood_524(tokio::time::Instant::now());
                }
                // 781 频道密码错误、2568 权限不足、频道已满等均带稳定错误码；密码本身不入日志。
                tracing::warn!(
                    target: "session",
                    client_id,
                    is_self,
                    from_channel_id,
                    to_channel_id = channel_id,
                    code = tsclient_error_code(&err),
                    error = %err,
                    "failed to move client to channel"
                );
                Err(crate::channel_tools::protocol_error(err))
            }
        }
    }

    pub(super) async fn channel_description(
        &self,
        channel_id: u64,
    ) -> Result<String, SessionError> {
        let client = self.connected().inspect_err(|err| {
            tracing::warn!(
                target: "session",
                channel_id,
                code = command_error_code(err),
                "failed to load channel description: not connected"
            );
        })?;
        let desc = match tsclient_rs::get_channel_description(&*client, channel_id, None).await {
            Ok(desc) => desc,
            Err(primary) => {
                tracing::debug!(
                    target: "session",
                    channel_id,
                    code = tsclient_error_code(&primary),
                    error = %primary,
                    "channel description lookup failed, falling back to channel info"
                );
                let info = tsclient_rs::get_channel_info(&*client, channel_id, None)
                    .await
                    .map_err(|err| {
                        tracing::warn!(
                            target: "session",
                            channel_id,
                            code = tsclient_error_code(&err),
                            error = %err,
                            "failed to load channel description"
                        );
                        crate::channel_tools::protocol_error(err)
                    })?;
                info.description.unwrap_or_default()
            }
        };
        Ok(crate::text_format::bbcode_to_markdown(&desc))
    }

    pub(super) fn build_welcome_message(
        profile: &ServerProfile,
        welcome_message: &str,
        at: u64,
    ) -> Option<TextMessageView> {
        let trimmed = welcome_message.trim();
        if trimmed.is_empty() {
            return None;
        }
        let normalized = crate::text_format::bbcode_to_markdown(trimmed);
        let normalized = normalized.trim();
        if normalized.is_empty() {
            return None;
        }
        let label = profile.label.trim();
        let from = if label.is_empty() {
            profile.host.clone()
        } else {
            label.to_string()
        };
        Some(TextMessageView {
            seq: 0,
            history_cursor: 0,
            from,
            from_uid: String::new(),
            from_id: 0,
            message: normalized.to_string(),
            target_mode: 3,
            target_id: 0,
            peer_uid: String::new(),
            from_self: false,
            at,
        })
    }

    pub(super) fn alloc_message_seq(&mut self) -> u64 {
        let seq = self.next_message_seq;
        self.next_message_seq = self.next_message_seq.saturating_add(1);
        seq
    }

    pub(super) fn clear_recent_messages(&mut self) {
        self.recent_messages.clear();
        self.recent_messages.shrink_to_fit();
        self.recent_messages_server_id = None;
        self.has_more_history = false;
        self.oldest_history_cursor = None;
        self.hydration.update(|snap| {
            snap.messages.clear();
            snap.messages.shrink_to_fit();
            snap.has_more_history = false;
            snap.oldest_history_cursor = None;
        });
    }

    pub(super) fn push_recent_message(&mut self, message: TextMessageView) {
        if self.recent_messages_server_id.is_none() {
            self.recent_messages_server_id = self.active_server_id.clone();
        }
        let mut evicted = false;
        while self.recent_messages.len() >= crate::HISTORY_LIMIT {
            self.recent_messages.pop_front();
            evicted = true;
        }
        self.recent_messages.push_back(Arc::new(message));
        if evicted {
            self.has_more_history = true;
            self.oldest_history_cursor = self
                .recent_messages
                .iter()
                .map(|m| m.history_cursor)
                .find(|&c| c > 0);
        } else if self.oldest_history_cursor.is_none() {
            self.oldest_history_cursor = self
                .recent_messages
                .iter()
                .map(|m| m.history_cursor)
                .find(|&c| c > 0);
        }
    }

    pub(super) async fn emit_history(&mut self, reconnecting: bool) {
        let Some(server_id) = self.active_server_id.clone() else {
            return;
        };
        if reconnecting
            && self.recent_messages_server_id.as_deref() == Some(server_id.as_str())
            && !self.recent_messages.is_empty()
        {
            let messages = self
                .recent_messages
                .iter()
                .map(|m| m.as_ref().clone())
                .collect();
            self.emit(SessionEvent::History {
                messages,
                has_more: self.has_more_history,
                oldest_cursor: self.oldest_history_cursor,
            });
            return;
        }
        let path = store::history_path(&self.store_path);
        match store::load_history_page(
            &path,
            &server_id,
            store::HistoryScopeFilter::All,
            None,
            crate::HISTORY_INITIAL_LOAD_LIMIT,
        )
        .await
        {
            Ok(mut page) => {
                self.resolve_history_messages(&mut page.messages);
                self.recent_messages.clear();
                self.recent_messages
                    .extend(page.messages.iter().cloned().map(Arc::new));
                self.recent_messages_server_id = Some(server_id);
                self.has_more_history = page.has_more;
                self.oldest_history_cursor = page.oldest_cursor;
                self.emit(SessionEvent::History {
                    messages: page.messages,
                    has_more: page.has_more,
                    oldest_cursor: page.oldest_cursor,
                });
            }
            Err(message) => {
                self.clear_recent_messages();
                self.recent_messages_server_id = Some(server_id);
                self.emit(SessionEvent::Log {
                    level: "warn".into(),
                    message: format!("failed to read message history: {message}"),
                });
            }
        }
    }

    pub(super) async fn load_history_page(
        &self,
        target_mode: Option<i32>,
        target_id: Option<u64>,
        peer_uid: Option<String>,
        before_cursor: Option<u64>,
        limit: usize,
    ) -> Result<crate::HistoryPageView, SessionError> {
        let server_id = self.active_server_id.clone().ok_or_else(|| {
            tracing::warn!(
                target: "session",
                "failed to load history page: not connected"
            );
            SessionError::NotConnected
        })?;
        let filter = match target_mode {
            Some(2) => store::HistoryScopeFilter::Channel(target_id.unwrap_or(0)),
            Some(3) => store::HistoryScopeFilter::Server,
            Some(1) => {
                let uid = peer_uid.unwrap_or_default();
                if uid.is_empty() {
                    return Ok(crate::HistoryPageView {
                        messages: Vec::new(),
                        has_more: false,
                        oldest_cursor: None,
                    });
                }
                store::HistoryScopeFilter::Direct(uid)
            }
            _ => store::HistoryScopeFilter::All,
        };
        let clamped_limit = limit.clamp(1, 200);
        let path = store::history_path(&self.store_path);
        let mut page =
            store::load_history_page(&path, &server_id, filter, before_cursor, clamped_limit)
                .await
                .map_err(|err| {
                    tracing::warn!(
                        target: "session",
                        error = %err,
                        "failed to load history page"
                    );
                    SessionError::Storage(err)
                })?;
        self.resolve_history_messages(&mut page.messages);
        Ok(crate::HistoryPageView {
            messages: page.messages,
            has_more: page.has_more,
            oldest_cursor: page.oldest_cursor,
        })
    }

    pub(super) async fn clear_history(&mut self) -> Result<(), SessionError> {
        let path = store::history_path(&self.store_path);
        if let Err(err) = store::clear_history(&path).await {
            tracing::warn!(
                target: "session",
                error = %err,
                "failed to clear local chat history"
            );
            return Err(SessionError::Storage(err));
        }
        self.clear_recent_messages();
        self.emit(SessionEvent::History {
            messages: Vec::new(),
            has_more: false,
            oldest_cursor: None,
        });
        tracing::info!(target: "session", "local chat history cleared");
        Ok(())
    }

    pub(super) fn resolve_self_uid(&self) -> String {
        if let Some(uid) = &self.self_uid
            && !uid.is_empty()
        {
            return uid.clone();
        }
        if let Some(client) = self.client.as_ref() {
            let uid = client.uid();
            if !uid.is_empty() {
                return uid;
            }
        }
        let Some(self_id) = self.self_client_id else {
            return String::new();
        };
        self.directory
            .find_non_empty_client_uid(self_id)
            .or_else(|| {
                self.client
                    .as_ref()?
                    .view()
                    .client(self_id)?
                    .uid
                    .filter(|uid| !uid.is_empty())
            })
            .unwrap_or_default()
    }

    pub(super) fn is_own_text_message(&self, message: &TextMessageView) -> bool {
        if message.from_self {
            return true;
        }
        if message.from_id > 0
            && let Some(self_id) = self.self_client_id
        {
            return message.from_id == self_id;
        }
        if message.target_mode == 1
            && message.target_id > 0
            && let Some(self_id) = self.self_client_id
        {
            return message.target_id != self_id as u64;
        }
        let self_uid = self.resolve_self_uid();
        !self_uid.is_empty() && message.from_uid == self_uid
    }

    pub(super) fn resolve_history_messages(&self, messages: &mut [TextMessageView]) {
        let self_uid = self.resolve_self_uid();
        for message in messages {
            if message.from_self {
                continue;
            }
            if message.target_mode == 1
                && !message.peer_uid.is_empty()
                && !message.from_uid.is_empty()
                && message.peer_uid != message.from_uid
            {
                message.from_self = true;
                continue;
            }
            if !self_uid.is_empty() {
                message.from_self = message.from_uid == self_uid;
            } else {
                message.from_self = self.is_own_text_message(message);
            }
        }
    }

    /// 补齐收到文本消息的路由归属：
    /// TeamSpeak 的 `notifytextmessage` 在频道消息（`target_mode == 2`）下不携带 `target`，
    /// `tsclient-rs` 会将其解析为 0；由于客户端只接收当前所在频道的消息，这里用 `self_channel_id` 补齐。
    pub(super) fn resolve_text_message_routing(&self, message: &mut TextMessageView) {
        if message.target_mode == 2 && message.target_id == 0 && self.self_channel_id != 0 {
            message.target_id = self.self_channel_id;
        }
        message.from_self = self.is_own_text_message(message);
        message.peer_uid = self.direct_peer_uid(message);
    }

    /// 私聊对端 UID：收到的是发送者；自己发出的回显按目标客户端 id 查当前快照。
    /// 频道与服务器广播没有单一对端，返回空串。
    pub(super) fn direct_peer_uid(&self, message: &TextMessageView) -> String {
        if message.target_mode != 1 {
            return String::new();
        }
        if !self.is_own_text_message(message) {
            return message.from_uid.clone();
        }
        self.directory
            .find_client_uid_by_u64(message.target_id)
            .or_else(|| {
                let clid = i32::try_from(message.target_id).ok()?;
                self.client
                    .as_ref()?
                    .view()
                    .client(clid)?
                    .uid
                    .filter(|uid| !uid.is_empty())
            })
            .unwrap_or_default()
    }
}

/// 按 UTF-8 字节上限切分文本消息。
///
/// 优先在空白处断开；找不到合适空白时退到字符边界。单个字符本身超过上限时
/// 独占一片，不切断 UTF-8。片与片之间的空白会被丢弃，语义与 TeamSpeakClaw 一致。
#[allow(dead_code)]
fn split_text_message(message: &str, max_bytes: usize) -> Vec<String> {
    assert!(max_bytes > 0, "max_bytes must be > 0");
    if message.len() <= max_bytes {
        return vec![message.to_string()];
    }

    let mut chunks = Vec::new();
    let mut start = 0;
    let len = message.len();

    while start < len {
        let mut end = (start + max_bytes).min(len);
        if end == len {
            chunks.push(message[start..].to_string());
            break;
        }

        while !message.is_char_boundary(end) {
            end -= 1;
        }
        if end == start {
            end = start + 1;
            while !message.is_char_boundary(end) {
                end += 1;
            }
        }

        // 只在最近 256 字节里找空白，避免为了一个空格把整片缩得太短。
        let lookback_start = end.saturating_sub(256).max(start);
        if lookback_start < end
            && let Some(relative) = message[lookback_start..end].rfind(char::is_whitespace)
        {
            let whitespace = lookback_start + relative;
            if whitespace > start {
                chunks.push(message[start..whitespace].to_string());
                let width = message[whitespace..]
                    .chars()
                    .next()
                    .map(char::len_utf8)
                    .unwrap_or(1);
                start = whitespace + width;
                continue;
            }
        }

        chunks.push(message[start..end].to_string());
        start = end;
    }

    chunks
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::actor::test_support::*;

    #[test]
    fn direct_peer_uid_uses_the_sender_or_resolves_the_echo_target() {
        let mut actor = audio_actor();
        actor.self_client_id = Some(7);
        actor.directory.set_snapshot_for_test(
            Vec::new(),
            vec![
                ClientView {
                    id: 7,
                    nickname: "Self".into(),
                    uid: "self".into(),
                    channel_id: 5,
                    client_type: ClientType::FlSpeak,
                    app_name: Some("FlSpeak".into()),
                    app_version: Some("0.1.12".into()),
                    ..ClientView::default()
                },
                ClientView {
                    id: 9,
                    nickname: "Peer".into(),
                    uid: "peer".into(),
                    channel_id: 5,
                    ..ClientView::default()
                },
            ],
        );

        let incoming = TextMessageView {
            seq: 0,
            history_cursor: 0,
            from: "Peer".into(),
            from_uid: "peer".into(),
            from_id: 9,
            message: "hi".into(),
            target_mode: 1,
            target_id: 7,
            peer_uid: String::new(),
            from_self: false,
            at: 1,
        };
        assert_eq!(actor.direct_peer_uid(&incoming), "peer");

        let echo = TextMessageView {
            seq: 0,
            history_cursor: 0,
            from: "Self".into(),
            from_uid: "self".into(),
            from_id: 7,
            message: "hello".into(),
            target_mode: 1,
            target_id: 9,
            peer_uid: String::new(),
            from_self: false,
            at: 2,
        };
        assert_eq!(actor.direct_peer_uid(&echo), "peer");

        let broadcast = TextMessageView {
            target_mode: 3,
            target_id: 0,
            ..echo
        };
        assert_eq!(actor.direct_peer_uid(&broadcast), "");
    }

    #[test]
    fn resolve_text_message_routing_fills_channel_id_when_missing() {
        let mut actor = audio_actor();
        actor.self_channel_id = 5;

        let mut channel_msg = TextMessageView {
            seq: 0,
            history_cursor: 0,
            from: "Self".into(),
            from_uid: "self".into(),
            from_id: 1,
            message: "hello channel".into(),
            target_mode: 2,
            target_id: 0,
            peer_uid: String::new(),
            from_self: false,
            at: 10,
        };
        actor.resolve_text_message_routing(&mut channel_msg);
        assert_eq!(channel_msg.target_id, 5);
        assert_eq!(channel_msg.peer_uid, "");

        let mut explicit_channel_msg = TextMessageView {
            target_id: 9,
            ..channel_msg.clone()
        };
        actor.resolve_text_message_routing(&mut explicit_channel_msg);
        assert_eq!(explicit_channel_msg.target_id, 9);

        let mut server_msg = TextMessageView {
            target_mode: 3,
            target_id: 0,
            ..channel_msg
        };
        actor.resolve_text_message_routing(&mut server_msg);
        assert_eq!(server_msg.target_id, 0);
    }

    #[tokio::test]
    async fn handle_signal_channel_text_message_persists_and_emits_channel_id() {
        let dir = std::env::temp_dir().join("flspeak-session-channel-msg-routing-test");
        let _ = tokio::fs::remove_dir_all(&dir).await;

        let mut actor = audio_actor();
        actor.store_path = dir.join("preferences.json");
        actor.active_server_id = Some("ts.example.com:9987".into());
        actor.self_channel_id = 42;
        let mut events = actor.events.subscribe();

        actor
            .handle_signal(SessionSignal::TextMessage {
                epoch: actor.connection_epoch,
                message: TextMessageView {
                    seq: 0,
                    history_cursor: 0,
                    from: "Self".into(),
                    from_uid: "self".into(),
                    from_id: 1,
                    message: "test".into(),
                    target_mode: 2,
                    target_id: 0,
                    peer_uid: String::new(),
                    from_self: false,
                    at: 100,
                },
            })
            .await;

        let event = events.recv().await.unwrap();
        match event {
            SessionEvent::TextMessage(msg) => {
                assert_eq!(msg.target_mode, 2);
                assert_eq!(msg.target_id, 42);
            }
            other => panic!("expected TextMessage, got {other:?}"),
        }

        let history_path = store::history_path(&actor.store_path);
        let loaded = store::load_history(&history_path, "ts.example.com:9987", 10)
            .await
            .unwrap();
        assert_eq!(loaded.len(), 1);
        assert_eq!(loaded[0].target_mode, 2);
        assert_eq!(loaded[0].target_id, 42);

        let _ = tokio::fs::remove_dir_all(&dir).await;
    }

    #[test]
    fn short_text_message_is_sent_as_one_chunk() {
        assert_eq!(split_text_message("hello", 8192), vec!["hello"]);
        assert_eq!(split_text_message("hello", 5), vec!["hello"]);
    }

    #[test]
    fn long_text_message_splits_on_utf8_boundaries() {
        let message = "a".repeat(10_000);
        let chunks = split_text_message(&message, 8192);
        assert_eq!(chunks.len(), 2);
        assert!(chunks.iter().all(|chunk| chunk.len() <= 8192));
        assert_eq!(chunks.concat(), message);
    }

    #[test]
    fn split_text_message_prefers_whitespace_and_preserves_text() {
        let chunks = split_text_message("hello world foo bar", 10);
        assert!(chunks.iter().all(|chunk| chunk.len() <= 10));
        let stripped: String = chunks
            .concat()
            .chars()
            .filter(|ch| !ch.is_whitespace())
            .collect();
        assert_eq!(stripped, "helloworldfoobar");
    }

    #[test]
    fn split_text_message_keeps_emoji_whole() {
        let chunks = split_text_message("a🥴bc", 2);
        assert_eq!(chunks, vec!["a", "🥴", "bc"]);
    }

    #[test]
    fn split_text_message_handles_fullwidth_space() {
        let message = "a\u{3000}b\u{3000}c";
        let chunks = split_text_message(message, 3);
        assert!(chunks.iter().all(|chunk| !chunk.is_empty()));
        assert_eq!(chunks.concat(), message);
    }

    #[test]
    fn build_welcome_message_uses_label_or_host_and_skips_blank() {
        let labeled = ServerProfile {
            id: "ts.example.com:9987".into(),
            label: " My Community ".into(),
            host: "ts.example.com".into(),
            port: 9987,
            ..ServerProfile::default()
        };
        let message = Actor::build_welcome_message(&labeled, "  Welcome to TS!  ", 42).unwrap();
        assert_eq!(message.from, "My Community");
        assert_eq!(message.from_uid, "");
        assert_eq!(message.from_id, 0);
        assert_eq!(message.message, "Welcome to TS!");
        assert_eq!(message.target_mode, 3);
        assert_eq!(message.target_id, 0);
        assert_eq!(message.at, 42);

        let unlabeled = ServerProfile {
            label: "   ".into(),
            ..labeled.clone()
        };
        let fallback = Actor::build_welcome_message(&unlabeled, "Hello", 99).unwrap();
        assert_eq!(fallback.from, "ts.example.com");

        assert!(Actor::build_welcome_message(&labeled, "  \n\t ", 100).is_none());
        assert!(Actor::build_welcome_message(&labeled, "[center]   [/center]", 101).is_none());

        let bbcode_welcome = concat!(
            "[COLOR=#ff55ff][I]Welcome notice[/I][/COLOR] ",
            "Portal [URL]https://portal.example.com/[/URL] ",
            "[COLOR=#FFD700][B]Client guide[/B] ",
            "[URL=https://docs.example.com/guide]Open guide [/URL][/COLOR]",
        );
        let converted = Actor::build_welcome_message(&labeled, bbcode_welcome, 102).unwrap();
        assert_eq!(
            converted.message,
            concat!(
                r##"<color hex="#ff55ff">*Welcome notice*</color> "##,
                "Portal [https://portal.example.com/](https://portal.example.com/) ",
                r##"<color hex="#ffd700">**Client guide** "##,
                "[Open guide ](https://docs.example.com/guide)</color>",
            )
        );
        assert!(!converted.from_self);
    }

    #[test]
    fn resolve_routing_and_history_compute_from_self_for_live_dm_and_legacy_records() {
        let mut actor = audio_actor();
        actor.self_client_id = Some(7);
        actor.self_channel_id = 42;
        actor.self_uid = Some("self-uid".into());
        actor.directory.insert_known_client_for_test(ClientView {
            id: 9,
            nickname: "Peer".into(),
            uid: "peer-uid".into(),
            channel_id: 42,
            ..ClientView::default()
        });

        let mut own_channel = TextMessageView {
            seq: 0,
            history_cursor: 0,
            from: "Self".into(),
            from_uid: "self-uid".into(),
            from_id: 7,
            message: "my channel msg".into(),
            target_mode: 2,
            target_id: 0,
            peer_uid: String::new(),
            from_self: false,
            at: 1,
        };
        actor.resolve_text_message_routing(&mut own_channel);
        assert!(own_channel.from_self);
        assert_eq!(own_channel.target_id, 42);
        assert_eq!(own_channel.peer_uid, "");

        let mut incoming_dm = TextMessageView {
            seq: 0,
            history_cursor: 0,
            from: "Peer".into(),
            from_uid: "peer-uid".into(),
            from_id: 9,
            message: "hi".into(),
            target_mode: 1,
            target_id: 7,
            peer_uid: String::new(),
            from_self: false,
            at: 2,
        };
        actor.resolve_text_message_routing(&mut incoming_dm);
        assert!(!incoming_dm.from_self);
        assert_eq!(incoming_dm.peer_uid, "peer-uid");

        let mut dm_echo = TextMessageView {
            seq: 0,
            history_cursor: 0,
            from: "Self".into(),
            from_uid: "self-uid".into(),
            from_id: 7,
            message: "echo".into(),
            target_mode: 1,
            target_id: 9,
            peer_uid: String::new(),
            from_self: false,
            at: 3,
        };
        actor.resolve_text_message_routing(&mut dm_echo);
        assert!(dm_echo.from_self);
        assert_eq!(dm_echo.peer_uid, "peer-uid");

        let mut history = vec![
            TextMessageView {
                seq: 0,
                history_cursor: 0,
                from: "Peer".into(),
                from_uid: "peer-uid".into(),
                from_id: 0,
                message: "legacy incoming dm".into(),
                target_mode: 1,
                target_id: 7,
                peer_uid: String::new(),
                from_self: false,
                at: 4,
            },
            TextMessageView {
                seq: 0,
                history_cursor: 0,
                from: "Self".into(),
                from_uid: "self-uid".into(),
                from_id: 0,
                message: "legacy own channel".into(),
                target_mode: 2,
                target_id: 42,
                peer_uid: String::new(),
                from_self: false,
                at: 5,
            },
            TextMessageView {
                seq: 0,
                history_cursor: 0,
                from: "Self".into(),
                from_uid: "other-slot".into(),
                from_id: 0,
                message: "outgoing dm history".into(),
                target_mode: 1,
                target_id: 9,
                peer_uid: "peer-uid".into(),
                from_self: false,
                at: 6,
            },
        ];
        actor.resolve_history_messages(&mut history);
        assert!(!history[0].from_self);
        assert!(history[1].from_self);
        assert!(history[2].from_self);
    }

    struct CapturingMiddleware {
        commands: Arc<std::sync::Mutex<Vec<String>>>,
        error_code: Option<u32>,
    }

    impl tsclient_rs::LineMiddleware for CapturingMiddleware {
        fn wrap(&self, _: tsclient_rs::LineSender) -> tsclient_rs::LineSender {
            let commands = Arc::clone(&self.commands);
            let error_code = self.error_code;
            Arc::new(
                move |line: tsclient_rs::CommandLine, _opts: tsclient_rs::LineOptions| {
                    commands.lock().unwrap().push(line.text);
                    Box::pin(async move {
                        match error_code {
                            Some(code) => Err(tsclient_rs::Error::ServerError {
                                code,
                                server_message: "refused".into(),
                                extra_message: None,
                                failed_permission_id: None,
                                failed_permission: None,
                            }),
                            None => Ok(Vec::new()),
                        }
                    })
                },
            )
        }
    }

    #[tokio::test]
    async fn move_to_channel_hashes_password_only_once_and_send_text_surfaces_errors() {
        let commands = Arc::new(std::sync::Mutex::new(Vec::new()));
        let client = connected_test_client(
            "Self",
            tsclient_rs::ClientOptions {
                line_middleware: vec![Box::new(CapturingMiddleware {
                    commands: Arc::clone(&commands),
                    error_code: Some(2568),
                })],
                ..Default::default()
            },
        )
        .await;
        let mut actor = audio_actor();
        actor.client = Some(Arc::new(client));

        let move_err = actor
            .move_to_channel(7, 42, Some("secret".into()))
            .await
            .unwrap_err();
        assert!(matches!(move_err, SessionError::PermissionDenied { .. }));

        let text_err = actor.send_text(2, 42, "hello".into()).await.unwrap_err();
        assert!(matches!(text_err, SessionError::PermissionDenied { .. }));

        let sent = commands.lock().unwrap().clone();
        let expected_single_hash =
            tsclient_rs::escape(&tsclient_rs::core::helpers::hash_password("secret")).0;
        let double_hash = tsclient_rs::escape(&tsclient_rs::core::helpers::hash_password(
            &tsclient_rs::core::helpers::hash_password("secret"),
        ))
        .0;
        assert!(
            sent[0].contains(&format!("cpw={expected_single_hash}")),
            "expected single-hashed cpw in {}",
            sent[0]
        );
        assert!(
            !sent[0].contains(&double_hash),
            "password must not be double-hashed in {}",
            sent[0]
        );
        assert!(sent[1].starts_with("sendtextmessage "));
    }

    #[tokio::test]
    async fn dm_typing_tracks_by_client_id_expires_clears_and_respects_sleep() {
        let mut actor = audio_actor();
        actor.connection_epoch = 3;
        actor.self_client_id = Some(1);
        actor.state = SessionState::Connected {
            client_id: 1,
            channel_id: 5,
            screen_share_supported: false,
        };
        let mut events = actor.events.subscribe();
        let base = Instant::now();

        // Two clones sharing the same UID must stay isolated by client_id.
        actor.handle_client_chat_composing(10, "shared-uid".into(), base);
        actor.handle_client_chat_composing(11, "shared-uid".into(), base);
        // Repeat composing for clid=10 extends TTL without emitting a duplicate event.
        actor.handle_client_chat_composing(10, "shared-uid".into(), base + Duration::from_secs(2));
        // Self composing is ignored.
        actor.handle_client_chat_composing(1, "self-uid".into(), base);

        let typing_events: Vec<Vec<crate::TypingPeerView>> =
            std::iter::from_fn(|| events.try_recv().ok())
                .filter_map(|ev| match ev {
                    SessionEvent::Typing { peers } => Some(peers),
                    _ => None,
                })
                .collect();
        assert_eq!(typing_events.len(), 2);
        assert_eq!(typing_events[1].len(), 2);
        assert_eq!(typing_events[1][0].client_id, 10);
        assert_eq!(typing_events[1][1].client_id, 11);

        // Incoming DM from clid=10 clears only clid=10 and leaves clid=11 intact.
        actor
            .handle_signal(SessionSignal::TextMessage {
                epoch: 3,
                message: TextMessageView {
                    seq: 0,
                    history_cursor: 0,
                    from: "CloneA".into(),
                    from_uid: "shared-uid".into(),
                    from_id: 10,
                    message: "hi".into(),
                    target_mode: 1,
                    target_id: 1,
                    peer_uid: String::new(),
                    from_self: false,
                    at: 1000,
                },
            })
            .await;
        let after_dm: Vec<Vec<crate::TypingPeerView>> =
            std::iter::from_fn(|| events.try_recv().ok())
                .filter_map(|ev| match ev {
                    SessionEvent::Typing { peers } => Some(peers),
                    _ => None,
                })
                .collect();
        assert_eq!(after_dm.len(), 1);
        assert_eq!(after_dm[0].len(), 1);
        assert_eq!(after_dm[0][0].client_id, 11);

        // ClientChatClosed clears clid=11.
        actor
            .handle_signal(SessionSignal::ClientChatClosed {
                epoch: 3,
                client_id: 11,
            })
            .await;
        assert!(matches!(
            events.try_recv(),
            Ok(SessionEvent::Typing { peers }) if peers.is_empty()
        ));

        // Expiry sweep drops timed-out peers after 6 seconds.
        actor.handle_client_chat_composing(12, "uid-12".into(), base);
        let _ = events.try_recv();
        actor.sweep_expired_dm_typing(base + Duration::from_secs(5));
        assert!(events.try_recv().is_err());
        actor.sweep_expired_dm_typing(base + Duration::from_secs(7));
        assert!(matches!(
            events.try_recv(),
            Ok(SessionEvent::Typing { peers }) if peers.is_empty()
        ));

        // ClientLeft clears active typing.
        actor.handle_client_chat_composing(13, "uid-13".into(), Instant::now());
        let _ = events.try_recv();
        actor
            .handle_signal(SessionSignal::ClientLeft {
                epoch: 3,
                id: 13,
                previous_is_server_query: None,
            })
            .await;
        let left_events: Vec<SessionEvent> =
            std::iter::from_fn(|| events.try_recv().ok()).collect();
        assert!(
            left_events
                .iter()
                .any(|ev| matches!(ev, SessionEvent::Typing { peers } if peers.is_empty()))
        );

        // Sleep suppresses Typing events; wakeup emits current live peers.
        actor.set_power_mode(PowerMode::ShallowSleep);
        let now = Instant::now();
        actor.handle_client_chat_composing(14, "uid-14".into(), now);
        assert!(events.try_recv().is_err());
        actor.set_power_mode(PowerMode::Foreground);
        let wakeup: Vec<SessionEvent> = std::iter::from_fn(|| events.try_recv().ok()).collect();
        assert!(wakeup.iter().any(|ev| matches!(
            ev,
            SessionEvent::Typing { peers }
                if peers.len() == 1 && peers[0].client_id == 14 && peers[0].uid == "uid-14"
        )));

        // Hydration snapshot includes active typing peers.
        let hydrated = actor.build_hydration_snapshot();
        assert_eq!(hydrated.typing_peers.len(), 1);
        assert_eq!(hydrated.typing_peers[0].client_id, 14);

        // Disconnect clears typing state.
        actor.invalidate_handlers();
        assert!(actor.dm_typing.is_empty());
    }

    #[tokio::test]
    async fn outbound_chat_composing_and_close_private_chat_send_wire_commands_silently() {
        let commands = Arc::new(std::sync::Mutex::new(Vec::new()));
        let client = connected_test_client(
            "Self",
            tsclient_rs::ClientOptions {
                line_middleware: vec![Box::new(CapturingMiddleware {
                    commands: Arc::clone(&commands),
                    error_code: Some(2568),
                })],
                ..Default::default()
            },
        )
        .await;
        let mut actor = audio_actor();
        actor.self_client_id = Some(1);
        actor.client = Some(Arc::new(client));

        // Ignored targets: invalid id and self.
        assert!(actor.send_chat_composing(0).await.is_ok());
        assert!(actor.send_chat_composing(1).await.is_ok());
        assert!(actor.close_private_chat(1).await.is_ok());
        assert!(commands.lock().unwrap().is_empty());

        // Valid remote peer sends exact TS3 commands and swallows protocol errors silently.
        assert!(actor.send_chat_composing(15).await.is_ok());
        assert!(actor.close_private_chat(15).await.is_ok());
        let sent = commands.lock().unwrap().clone();
        assert_eq!(sent.len(), 2);
        assert!(sent[0].starts_with("clientchatcomposing clid=15"));
        assert!(sent[1].starts_with("clientchatclosed clid=15"));
    }
}
