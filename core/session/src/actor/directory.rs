use std::collections::{HashSet, VecDeque};

use super::snapshot::*;
use super::*;

pub(super) type SnapshotPair = (Vec<ChannelView>, Vec<ClientView>);

pub(super) enum SnapshotDiff {
    Full(Vec<ChannelView>, Vec<ClientView>),
    ChannelsOnly(Vec<ChannelView>),
}

pub(super) struct SnapshotCommit {
    pub(super) emitted: Option<SnapshotDiff>,
    pub(super) self_uid: Option<String>,
}

pub(super) struct ClientFlagsPatch<'a> {
    pub(super) input_muted: Option<bool>,
    pub(super) output_muted: Option<bool>,
    pub(super) has_input_hardware: Option<bool>,
    pub(super) has_output_hardware: Option<bool>,
    pub(super) away: Option<bool>,
    pub(super) away_message: Option<&'a String>,
}

#[cfg(test)]
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum SubscribeTestOp {
    Subscribe,
    Unsubscribe,
}

#[cfg(test)]
type SubscribeTestHook =
    Box<dyn FnMut(SubscribeTestOp, u64) -> Result<(), tsclient_rs::Error> + Send>;

/// 目录快照、按需订阅队列与成员权限探测缓存状态。
#[derive(Default)]
pub(super) struct DirectoryState {
    last_snapshot: Option<(Vec<ChannelView>, Vec<ClientView>)>,
    known_clients: HashMap<i32, ClientView>,
    channel_list_allowed: Option<bool>,
    client_list_allowed: Option<bool>,
    subscribed_all_channels: bool,
    subscribed_channels: VecDeque<u64>,
    denied_subscribe_channels: HashSet<u64>,
    last_view_revision: u64,
    view_live_logged: bool,
    self_server_groups: Vec<u64>,
    channel_tools: crate::channel_tools::ChannelTools,
    #[cfg(test)]
    test_channel_info: HashMap<u64, ChannelInfoLookup>,
    #[cfg(test)]
    test_subscribe_hook: Option<SubscribeTestHook>,
}

impl DirectoryState {
    pub(super) fn reset_on_disconnect(&mut self) {
        self.last_snapshot = None;
        self.known_clients.clear();
        self.known_clients.shrink_to_fit();
        self.reset_permissions();
        self.denied_subscribe_channels.shrink_to_fit();
        self.subscribed_all_channels = false;
        self.subscribed_channels.clear();
        self.subscribed_channels.shrink_to_fit();
        self.last_view_revision = 0;
        self.view_live_logged = false;
        self.self_server_groups.clear();
        self.self_server_groups.shrink_to_fit();
        self.channel_tools = Default::default();
    }

    /// 进入深休眠时回收已清空目录容器的堆容量，不丢失在线目录与订阅语义。
    pub(super) fn shrink_idle_on_deep_sleep(&mut self) {
        if self.known_clients.is_empty() {
            self.known_clients.shrink_to_fit();
        }
        if self.subscribed_channels.is_empty() {
            self.subscribed_channels.shrink_to_fit();
        }
        if self.denied_subscribe_channels.is_empty() {
            self.denied_subscribe_channels.shrink_to_fit();
        }
        if self.self_server_groups.is_empty() {
            self.self_server_groups.shrink_to_fit();
        }
    }

    pub(super) fn reset_on_channel_change(&mut self) {
        self.reset_permissions();
    }

    pub(super) fn reset_permissions(&mut self) {
        self.channel_list_allowed = None;
        self.client_list_allowed = None;
        self.denied_subscribe_channels.clear();
        self.channel_tools.reset_definitions();
    }

    pub(super) fn channel_list_allowed(&self) -> Option<bool> {
        self.channel_list_allowed
    }

    pub(super) fn set_channel_list_allowed(&mut self, allowed: bool) {
        self.channel_list_allowed = Some(allowed);
    }

    pub(super) fn client_list_allowed(&self) -> Option<bool> {
        self.client_list_allowed
    }

    pub(super) fn set_client_list_allowed(&mut self, allowed: bool) {
        self.client_list_allowed = Some(allowed);
    }

    pub(super) fn subscribed_all_channels(&self) -> bool {
        self.subscribed_all_channels
    }

    pub(super) fn set_subscribed_all_channels(&mut self, subscribed: bool) {
        self.subscribed_all_channels = subscribed;
        if subscribed {
            self.subscribed_channels.clear();
            self.subscribed_channels.shrink_to_fit();
            self.denied_subscribe_channels.clear();
            self.denied_subscribe_channels.shrink_to_fit();
        }
    }

    pub(super) fn is_subscribe_denied(&self, channel_id: u64) -> bool {
        self.denied_subscribe_channels.contains(&channel_id)
    }

    pub(super) fn mark_subscribe_denied(&mut self, channel_id: u64) {
        self.subscribed_channels.retain(|&cid| cid != channel_id);
        self.denied_subscribe_channels.insert(channel_id);
    }

    pub(super) fn touch_subscribed_channel(&mut self, channel_id: u64) -> bool {
        if let Some(pos) = self
            .subscribed_channels
            .iter()
            .position(|&cid| cid == channel_id)
        {
            self.subscribed_channels.remove(pos);
            self.subscribed_channels.push_back(channel_id);
            true
        } else {
            false
        }
    }

    pub(super) fn record_subscribed_channel(&mut self, channel_id: u64) {
        self.denied_subscribe_channels.remove(&channel_id);
        self.subscribed_channels.retain(|&cid| cid != channel_id);
        self.subscribed_channels.push_back(channel_id);
    }

    pub(super) fn pop_evictable_channel(&mut self, protected: &[u64]) -> Option<u64> {
        let pos = self
            .subscribed_channels
            .iter()
            .position(|cid| !protected.contains(cid))?;
        self.subscribed_channels.remove(pos)
    }

    pub(super) fn remove_subscribed_channel(&mut self, channel_id: u64) {
        self.subscribed_channels.retain(|&cid| cid != channel_id);
    }

    pub(super) fn advance_view_revision(&mut self, revision: u64) -> bool {
        if revision > self.last_view_revision {
            self.last_view_revision = revision;
            true
        } else {
            false
        }
    }

    /// 每次连接只在首个目录视图就绪时返回一次 `true`，用于落里程碑日志。
    pub(super) fn take_first_live_view(&mut self) -> bool {
        !std::mem::replace(&mut self.view_live_logged, true)
    }

    pub(super) fn should_prune_departed(&self, from_directory_only: bool) -> bool {
        !from_directory_only
            || self.subscribed_all_channels
            || self.client_list_allowed == Some(false)
    }

    pub(super) fn normalize_server_groups(groups: &[u64]) -> Vec<u64> {
        let mut normalized: Vec<u64> = groups.iter().copied().filter(|&g| g != 0).collect();
        normalized.sort_unstable();
        normalized.dedup();
        normalized
    }

    pub(super) fn set_self_server_groups(&mut self, groups: &[u64]) {
        self.self_server_groups = Self::normalize_server_groups(groups);
    }

    pub(super) fn sync_self_server_groups(&mut self, groups: &[u64]) -> bool {
        let normalized = Self::normalize_server_groups(groups);
        if self.self_server_groups != normalized {
            self.self_server_groups = normalized;
            self.reset_permissions();
            true
        } else {
            false
        }
    }

    #[cfg(test)]
    pub(super) fn set_test_channel_info(&mut self, channel_id: u64, info: ChannelInfoLookup) {
        self.test_channel_info.insert(channel_id, info);
    }

    #[cfg(test)]
    pub(super) fn take_test_channel_info(&self, channel_id: u64) -> Option<ChannelInfoLookup> {
        self.test_channel_info.get(&channel_id).cloned()
    }

    pub(super) fn channel_tools_mut(&mut self) -> &mut crate::channel_tools::ChannelTools {
        &mut self.channel_tools
    }

    pub(super) fn snapshot_slices(&self) -> (&[ChannelView], &[ClientView]) {
        self.last_snapshot
            .as_ref()
            .map(|(channels, clients)| (channels.as_slice(), clients.as_slice()))
            .unwrap_or((&[], &[]))
    }

    pub(super) fn snapshot_clone(&self) -> Option<SnapshotPair> {
        self.last_snapshot.clone()
    }

    pub(super) fn known_client_row(&self, id: i32) -> Option<ClientView> {
        self.known_clients.get(&id).cloned().or_else(|| {
            self.last_snapshot
                .as_ref()
                .and_then(|(_, clients)| clients.iter().find(|client| client.id == id).cloned())
        })
    }

    pub(super) fn upsert_client(&mut self, client: ClientView) {
        self.known_clients.insert(client.id, client.clone());
        if let Some((_, clients)) = &mut self.last_snapshot {
            match clients.iter_mut().find(|existing| existing.id == client.id) {
                Some(existing) => *existing = client,
                None => clients.push(client),
            }
            sort_clients(clients);
        }
    }

    pub(super) fn update_existing_client(&mut self, client: ClientView) {
        self.known_clients.insert(client.id, client.clone());
        if let Some((_, clients)) = &mut self.last_snapshot
            && let Some(existing) = clients.iter_mut().find(|existing| existing.id == client.id)
        {
            *existing = client;
            sort_clients(clients);
        }
    }

    pub(super) fn remove_client(&mut self, id: i32) {
        self.known_clients.remove(&id);
        if let Some((_, clients)) = &mut self.last_snapshot {
            clients.retain(|client| client.id != id);
        }
    }

    pub(super) fn update_client_flags(&mut self, id: i32, patch: ClientFlagsPatch<'_>) {
        let apply = |row: &mut ClientView| {
            if let Some(value) = patch.input_muted {
                row.input_muted = Some(value);
            }
            if let Some(value) = patch.output_muted {
                row.output_muted = Some(value);
            }
            if let Some(value) = patch.has_input_hardware {
                row.has_input_hardware = Some(value);
            }
            if let Some(value) = patch.has_output_hardware {
                row.has_output_hardware = Some(value);
            }
            if let Some(value) = patch.away {
                row.away = Some(value);
            }
            if let Some(value) = patch.away_message {
                row.away_message = Some(value.clone());
            }
        };
        if let Some(row) = self.known_clients.get_mut(&id) {
            apply(row);
        }
        if let Some((_, clients)) = &mut self.last_snapshot
            && let Some(row) = clients.iter_mut().find(|client| client.id == id)
        {
            apply(row);
        }
    }

    pub(super) fn snapshot_client_uid(&self, id: i32) -> Option<String> {
        self.last_snapshot.as_ref().and_then(|(_, clients)| {
            clients
                .iter()
                .find(|client| client.id == id && !client.uid.is_empty())
                .map(|client| client.uid.clone())
        })
    }

    pub(super) fn find_non_empty_client_uid(&self, id: i32) -> Option<String> {
        self.snapshot_client_uid(id).or_else(|| {
            self.known_clients
                .get(&id)
                .filter(|client| !client.uid.is_empty())
                .map(|client| client.uid.clone())
        })
    }

    pub(super) fn find_client_uid_by_u64(&self, target_id: u64) -> Option<String> {
        self.last_snapshot
            .as_ref()
            .and_then(|(_, clients)| {
                clients
                    .iter()
                    .find(|client| client.id as u64 == target_id)
                    .map(|client| client.uid.clone())
            })
            .or_else(|| {
                i32::try_from(target_id)
                    .ok()
                    .and_then(|id| self.known_clients.get(&id))
                    .map(|client| client.uid.clone())
            })
    }

    pub(super) fn snapshot_client_channel(&self, clid: i32) -> Option<u64> {
        self.last_snapshot
            .as_ref()
            .and_then(|(_, clients)| clients.iter().find(|c| c.id == clid))
            .map(|client| client.channel_id)
            .filter(|channel| *channel != 0)
    }

    fn sync_clients_cache(
        &mut self,
        clients: &[ClientView],
        self_client_id: Option<i32>,
    ) -> Option<String> {
        self.known_clients = clients
            .iter()
            .map(|client| (client.id, client.clone()))
            .collect();
        self_client_id
            .and_then(|self_id| self.known_clients.get(&self_id))
            .filter(|me| !me.uid.is_empty())
            .map(|me| me.uid.clone())
    }

    pub(super) fn commit_snapshot(
        &mut self,
        channels: Vec<ChannelView>,
        clients: Vec<ClientView>,
        force: bool,
        self_client_id: Option<i32>,
    ) -> SnapshotCommit {
        let self_uid = self.sync_clients_cache(&clients, self_client_id);
        let emitted = match self.last_snapshot.as_ref() {
            None => {
                self.last_snapshot = Some((channels.clone(), clients.clone()));
                Some(SnapshotDiff::Full(channels, clients))
            }
            Some((old_channels, old_clients)) => {
                if force || old_clients != &clients {
                    self.last_snapshot = Some((channels.clone(), clients.clone()));
                    Some(SnapshotDiff::Full(channels, clients))
                } else if old_channels != &channels {
                    self.last_snapshot = Some((channels.clone(), clients.clone()));
                    Some(SnapshotDiff::ChannelsOnly(channels))
                } else {
                    None
                }
            }
        };
        SnapshotCommit { emitted, self_uid }
    }

    pub(super) fn commit_channels_only(
        &mut self,
        channels: Vec<ChannelView>,
    ) -> Option<Vec<ChannelView>> {
        let (old_channels, _) = self.last_snapshot.as_mut()?;
        if *old_channels == channels {
            return None;
        }
        *old_channels = channels.clone();
        Some(channels)
    }

    pub(super) fn collect_subtree_ids(&self, root_id: u64) -> Vec<u64> {
        let Some((channels, _)) = self.last_snapshot.as_ref() else {
            return vec![root_id];
        };
        let mut children_by_parent: HashMap<u64, Vec<u64>> = HashMap::new();
        for channel in channels {
            children_by_parent
                .entry(channel.parent_id)
                .or_default()
                .push(channel.id);
        }
        let mut visited = HashSet::new();
        let mut queue = VecDeque::new();
        let mut result = Vec::new();
        visited.insert(root_id);
        queue.push_back(root_id);
        while let Some(id) = queue.pop_front() {
            result.push(id);
            if let Some(children) = children_by_parent.get(&id) {
                for &child_id in children {
                    if visited.insert(child_id) {
                        queue.push_back(child_id);
                    }
                }
            }
        }
        result
    }

    pub(super) fn remove_channel_subtree(
        &mut self,
        root_id: u64,
        live_channels: Option<Vec<ChannelView>>,
    ) -> (Vec<u64>, Option<Vec<ChannelView>>) {
        let removed_ids = self.collect_subtree_ids(root_id);
        let removed_set: HashSet<u64> = removed_ids.iter().copied().collect();
        self.subscribed_channels
            .retain(|cid| !removed_set.contains(cid));
        self.denied_subscribe_channels
            .retain(|cid| !removed_set.contains(cid));

        let next_channels = if let Some(channels) = live_channels {
            Some(channels)
        } else if let Some((existing, _)) = self.last_snapshot.as_ref() {
            let mut channels = existing.clone();
            if let Some(target) = channels.iter().find(|ch| ch.id == root_id).cloned() {
                for sibling in &mut channels {
                    if sibling.id != root_id
                        && sibling.parent_id == target.parent_id
                        && sibling.order == Some(root_id)
                    {
                        sibling.order = target.order;
                    }
                }
            }
            channels.retain(|ch| !removed_set.contains(&ch.id));
            Some(order_channels(channels))
        } else {
            None
        };

        let emitted = next_channels.and_then(|channels| self.commit_channels_only(channels));
        (removed_ids, emitted)
    }

    pub(super) fn update_snapshot_clients_if_changed(
        &mut self,
        clients: Vec<ClientView>,
        self_client_id: Option<i32>,
    ) -> SnapshotCommit {
        let Some((channels, old_clients)) = self.last_snapshot.as_ref() else {
            return SnapshotCommit {
                emitted: None,
                self_uid: None,
            };
        };
        if old_clients == &clients {
            return SnapshotCommit {
                emitted: None,
                self_uid: None,
            };
        }
        let channels = channels.clone();
        let self_uid = self.sync_clients_cache(&clients, self_client_id);
        self.last_snapshot = Some((channels.clone(), clients.clone()));
        SnapshotCommit {
            emitted: Some(SnapshotDiff::Full(channels, clients)),
            self_uid,
        }
    }

    #[cfg(test)]
    pub(super) fn set_snapshot_for_test(
        &mut self,
        channels: Vec<ChannelView>,
        clients: Vec<ClientView>,
    ) {
        self.last_snapshot = Some((channels, clients));
    }

    #[cfg(test)]
    pub(super) fn insert_known_client_for_test(&mut self, client: ClientView) {
        self.known_clients.insert(client.id, client);
    }

    #[cfg(test)]
    pub(super) fn subscribed_channels(&self) -> Vec<u64> {
        self.subscribed_channels.iter().copied().collect()
    }

    #[cfg(test)]
    pub(super) fn self_server_groups(&self) -> &[u64] {
        &self.self_server_groups
    }
}

impl Actor {
    pub(super) async fn list_channels(&mut self) -> Result<Vec<ChannelView>, SessionError> {
        let client = self.connected()?;
        let channels = self.read_channel_directory(&client, false, false).await?;
        Ok(order_channel_views(channels))
    }

    pub(super) async fn list_clients(&mut self) -> Result<Vec<ClientView>, SessionError> {
        let client = self.connected()?;
        let (mut rows, _) = self.read_clients(&client).await?;
        self.enrich_clients(&mut rows);
        sort_clients(&mut rows);
        Ok(rows)
    }

    /// 成员列表：全服订阅且视图就绪时直接零 IO 读 `ViewStore`；按需订阅降级时按权限调用
    /// `list_clients` 并与 `ViewStore` 合并，再保证自己这一行可信。
    /// 返回 `(成员列表, 是否仅来自内存目录视图)`。
    pub(super) async fn read_clients(
        &mut self,
        client: &Arc<Client>,
    ) -> Result<(Vec<ClientView>, bool), SessionError> {
        let view_live = client.view_status() == tsclient_rs::ViewStatus::Live;
        let view_clients = client.clients();
        if !view_clients.is_empty() {
            self.sync_avatar_hashes_from_clients(&view_clients);
        }
        if self.directory.subscribed_all_channels() && view_live {
            let mut rows: Vec<ClientView> =
                view_clients.into_iter().map(ClientView::from).collect();
            self.ensure_self_row(client, &mut rows).await;
            return Ok((rows, true));
        }
        if self.directory.client_list_allowed() == Some(false) {
            if !view_live && view_clients.is_empty() {
                return Err(SessionError::Protocol(
                    "member directory is not ready".into(),
                ));
            }
            let mut rows: Vec<ClientView> =
                view_clients.into_iter().map(ClientView::from).collect();
            self.ensure_self_row(client, &mut rows).await;
            return Ok((rows, true));
        }

        let listed = tsclient_rs::list_clients(
            client,
            tsclient_rs::ClientListOptions {
                uid: true,
                away: true,
                voice: true,
                groups: true,
                icon: true,
                badges: true,
                country: true,
                info: true,
                ..Default::default()
            },
        )
        .await;
        let (mut rows, from_directory_only) = match listed {
            Ok(listed) => {
                self.directory.set_client_list_allowed(true);
                // clientlist 不请求头像标志（通常为 None）；仅在显式带回非空 hash 时补充记录，绝不用 None 覆盖视图状态。
                for info in &listed {
                    if let Some(ref hash) = info.avatar_hash
                        && !hash.is_empty()
                        && let Some(uid) = info.uid.as_deref()
                        && !uid.is_empty()
                    {
                        self.record_avatar_hash(uid, Some(hash.clone()), false);
                    }
                }
                (merged_clients(listed, view_clients), false)
            }
            Err(err) => {
                if is_permission_denied(&err) {
                    self.directory.set_client_list_allowed(false);
                    tracing::warn!(
                        target: "session",
                        code = "2568",
                        view_live,
                        "server refused clientlist; member directory degrades to the restricted view"
                    );
                    if !view_live && view_clients.is_empty() {
                        return Err(protocol_error(err));
                    }
                    (
                        view_clients.into_iter().map(ClientView::from).collect(),
                        true,
                    )
                } else {
                    // 视图还没同步完且无成员时回退到原错误。
                    if view_clients.is_empty() {
                        return Err(protocol_error(err));
                    }
                    (
                        view_clients.into_iter().map(ClientView::from).collect(),
                        true,
                    )
                }
            }
        };
        self.ensure_self_row(client, &mut rows).await;
        Ok((rows, from_directory_only))
    }

    /// 自身行修补：优先从 `ViewStore::self_client()` 或已知频道无网补齐；首次未知再用 `whoami` 学习。
    async fn ensure_self_row(&mut self, client: &Arc<Client>, rows: &mut Vec<ClientView>) {
        let Some(self_id) = self.self_client_id else {
            return;
        };
        let known = rows.iter().find(|row| row.id == self_id);
        if known.is_some_and(|row| row.channel_id != 0) {
            self.patch_self_row(rows);
            return;
        }
        if let Some(me) = client.self_client() {
            if let Some(uid) = me.uid.as_deref()
                && !uid.is_empty()
                && let Some(ref hash) = me.avatar_hash
                && !hash.is_empty()
            {
                self.record_avatar_hash(uid, Some(hash.clone()), false);
            }
            if me.channel_id != 0 {
                let view = ClientView::from(me);
                match rows.iter_mut().find(|row| row.id == self_id) {
                    Some(row) => *row = view,
                    None => rows.push(view),
                }
                self.patch_self_row(rows);
                return;
            }
        }
        if self.self_channel_id != 0 {
            self.patch_self_row(rows);
            return;
        }
        if let Ok(me) = tsclient_rs::who_am_i(client).await
            && me.channel_id != 0
        {
            let uid = if !me.uid.is_empty() {
                me.uid
            } else {
                client.uid()
            };
            let view = ClientView {
                id: self_id,
                nickname: me.nickname,
                uid,
                channel_id: me.channel_id,
                client_type: ClientType::FlSpeak,
                app_name: Some("FlSpeak".into()),
                app_version: Some(env!("CARGO_PKG_VERSION").into()),
                capabilities: self.open_protocol.effective_identity().capabilities,
                ..ClientView::default()
            };
            match rows.iter_mut().find(|row| row.id == self_id) {
                Some(row) => *row = view,
                None => rows.push(view),
            }
            self.patch_self_row(rows);
            return;
        }
        // 部分服务器禁 whoami 或返回 channel_id=0 时，回退 clientinfo。
        let info = match tsclient_rs::get_client_info(client, self_id).await {
            Ok(info) => info,
            Err(err) => {
                self.emit(SessionEvent::Log {
                    level: "debug".into(),
                    message: format!("failed to complete the self row: {err}"),
                });
                return;
            }
        };
        // whoami 的键是 client_*（client_channel_id 即 cid）；clientinfo 用 cid。
        let channel_id = info
            .get("client_channel_id")
            .or_else(|| info.get("cid"))
            .and_then(|value| value.parse::<u64>().ok())
            .filter(|value| *value != 0);
        let Some(channel_id) = channel_id else {
            return;
        };
        let uid = info
            .get("client_unique_identifier")
            .cloned()
            .unwrap_or_default();
        if !uid.is_empty()
            && let Some(raw_hash) = info.get("client_flag_avatar")
        {
            let hash = (!raw_hash.is_empty()).then(|| raw_hash.clone());
            self.record_avatar_hash(&uid, hash, false);
        }
        let view = ClientView {
            id: self_id,
            nickname: info
                .get("client_nickname")
                .map(|value| unescape_text(value))
                .unwrap_or_default(),
            uid,
            channel_id,
            talk_power: info
                .get("client_talk_power")
                .and_then(|value| value.parse::<i32>().ok())
                .unwrap_or(0),
            input_muted: info
                .get("client_input_muted")
                .or_else(|| info.get("client_flag_input_muted"))
                .map(|value| value == "1"),
            output_muted: info
                .get("client_output_muted")
                .or_else(|| info.get("client_flag_output_muted"))
                .map(|value| value == "1"),
            output_only_muted: info
                .get("client_outputonly_muted")
                .map(|value| value == "1"),
            has_input_hardware: info.get("client_input_hardware").map(|value| value == "1"),
            has_output_hardware: info.get("client_output_hardware").map(|value| value == "1"),
            away: info.get("client_away").map(|value| value == "1"),
            away_message: info
                .get("client_away_message")
                .filter(|value| !value.is_empty())
                .map(|value| unescape_text(value)),
            is_priority_speaker: info
                .get("client_is_priority_speaker")
                .map(|value| value == "1"),
            is_recording: info.get("client_is_recording").map(|value| value == "1"),
            icon_id: info
                .get("client_icon_id")
                .and_then(|value| value.parse::<i64>().ok())
                .map(|value| value as u32)
                .filter(|&id| id != 0),
            channel_group_id: info
                .get("client_channel_group_id")
                .and_then(|value| value.parse::<u64>().ok()),
            server_groups: info
                .get("client_servergroups")
                .map(|raw| {
                    raw.split(',')
                        .filter_map(|token| token.parse::<u64>().ok())
                        .collect()
                })
                .unwrap_or_default(),
            country: info.get("client_country").cloned(),
            is_streaming: info
                .get("client_is_streaming")
                .is_some_and(|value| value == "1"),
            client_type: ClientType::FlSpeak,
            app_name: Some("FlSpeak".into()),
            app_version: Some(env!("CARGO_PKG_VERSION").into()),
            capabilities: self.open_protocol.effective_identity().capabilities,
            bot_commands: Vec::new(),
            bot_commands_loaded: false,
            bot_command_prefix: None,
        };
        match rows.iter_mut().find(|row| row.id == self_id) {
            Some(row) => *row = view,
            None => rows.push(view),
        }
        self.patch_self_row(rows);
    }

    /// 已知自己频道时的无网修补：目录推送对 TS6 服务器永远给 0 频道的自己，
    /// 用会话状态里确认过的频道与本地语音状态按 dirty 掩码合并补齐，缺行则合成。
    fn patch_self_row(&mut self, rows: &mut Vec<ClientView>) {
        let Some(self_id) = self.self_client_id else {
            return;
        };
        let local = self.local_voice_flags();
        match rows.iter_mut().find(|row| row.id == self_id) {
            Some(row) => {
                if row.channel_id == 0 {
                    row.channel_id = self.self_channel_id;
                }
                let resolved = self.voice_report.resolve_self_flags(
                    &local,
                    row.input_muted,
                    row.output_muted,
                    row.away,
                    row.away_message.as_deref(),
                );
                row.input_muted = Some(resolved.input_muted);
                row.output_muted = Some(resolved.output_muted);
                row.has_input_hardware = Some(local.input_hardware);
                row.has_output_hardware = Some(local.output_hardware);
                row.away = Some(resolved.away);
                row.away_message = resolved.row_away_message();
            }
            None => rows.push(ClientView {
                id: self_id,
                nickname: self
                    .reconnect
                    .last_nickname()
                    .map(str::to_string)
                    .unwrap_or_default(),
                uid: self.self_uid.clone().unwrap_or_default(),
                channel_id: self.self_channel_id,
                input_muted: Some(local.input_muted),
                output_muted: Some(local.output_muted),
                has_input_hardware: Some(local.input_hardware),
                has_output_hardware: Some(local.output_hardware),
                away: Some(local.away),
                away_message: local.row_away_message(),
                client_type: ClientType::FlSpeak,
                app_name: Some("FlSpeak".into()),
                app_version: Some(env!("CARGO_PKG_VERSION").into()),
                capabilities: self.open_protocol.effective_identity().capabilities,
                ..ClientView::default()
            }),
        }
    }

    pub(super) async fn refresh_snapshot(&mut self, force: bool) -> Result<(), SessionError> {
        self.refresh_snapshot_inner(force, false).await
    }

    pub(super) async fn refresh_snapshot_inner(
        &mut self,
        force: bool,
        bypass_live_view: bool,
    ) -> Result<(), SessionError> {
        let Some(client) = self.client.clone() else {
            return Ok(());
        };
        let mut failures = Vec::new();

        let raw_channels = match self
            .read_channel_directory(&client, true, bypass_live_view)
            .await
        {
            Ok(channels) => Some(channels),
            Err(err) => {
                failures.push(format!("channel directory: {err}"));
                None
            }
        };

        let incoming_clients = match self.read_clients(&client).await {
            Ok((clients, from_directory_only)) => Some((clients, from_directory_only)),
            Err(err) => {
                failures.push(format!("member list: {err}"));
                None
            }
        };

        if failures.len() == 2 {
            return Err(SessionError::Protocol(failures.join("; ")));
        }
        for failure in failures {
            self.emit(SessionEvent::Log {
                level: "warn".into(),
                message: format!("failed to refresh part of the directory: {failure}"),
            });
        }

        let (mut self_codec, mut self_codec_quality) = client
            .channel(self.self_channel_id)
            .map(|c| (c.codec, c.codec_quality))
            .unwrap_or((None, None));
        if (self_codec.is_none() || self_codec_quality.is_none())
            && let Some(ref list) = raw_channels
            && let Some(ch) = list.iter().find(|c| c.id == self.self_channel_id)
        {
            self_codec = self_codec.or(ch.codec);
            self_codec_quality = self_codec_quality.or(ch.codec_quality);
        }
        let incoming_channels = raw_channels.map(order_channel_views);
        let (channels, clients) = self.prepare_merged_snapshot(incoming_channels, incoming_clients);

        if self_codec.is_none() && self.self_channel_id != 0 {
            match fetch_channel_info(&client, self.self_channel_id).await {
                Ok(found) => {
                    self_codec = found.codec;
                    self_codec_quality = self_codec_quality.or(found.codec_quality);
                }
                Err(err) => self.emit(SessionEvent::Log {
                    level: "warn".into(),
                    message: format!("failed to read the current channel codec: {err}"),
                }),
            }
        }

        if let Some(self_id) = self.self_client_id
            && let Some(me) = clients.iter().find(|client| client.id == self_id)
        {
            // cid=0 的行说明这路数据没带频道，不能拿它重置自己的真实频道。
            if me.channel_id != 0 && me.channel_id != self.self_channel_id {
                self.apply_self_channel(me.channel_id, self_codec, self_codec_quality);
                if self.open_protocol.self_channel_id() == 0 {
                    self.open_protocol_self_moved(me.channel_id);
                }
            } else {
                self.apply_channel_codec(self_codec, self_codec_quality);
            }
        }

        self.last_directory_sync = Some(Instant::now());
        self.commit_snapshot(channels, clients, force);
        Ok(())
    }

    pub(super) async fn subscribe_all_channels(&mut self) {
        let Ok(client) = self.connected() else {
            return;
        };
        match tsclient_rs::subscribe_all_channels(&client).await {
            Ok(()) => {
                self.directory.set_subscribed_all_channels(true);
            }
            Err(err) => {
                self.directory.set_subscribed_all_channels(false);
                let reason = if is_permission_denied(&err) {
                    "insufficient permissions"
                } else if is_subscribe_limit_exceeded(&err) {
                    "max channel subscription limit exceeded"
                } else {
                    "server rejected request"
                };
                self.emit(SessionEvent::Log {
                    level: "warn".into(),
                    message: format!(
                        "failed to subscribe to all channels ({reason}); falling back to on-demand channel subscriptions: {err}"
                    ),
                });
            }
        }
    }

    /// 按需订阅降级模式下订阅指定频道：命中黑名单或已订阅时跳过；超限时按 LRU 淘汰最早的非当前频道后重试。
    pub(super) async fn ensure_channel_subscribed(&mut self, channel_id: u64) {
        if channel_id == 0
            || self.directory.subscribed_all_channels()
            || self.directory.is_subscribe_denied(channel_id)
        {
            return;
        }
        if self.directory.touch_subscribed_channel(channel_id) {
            return;
        }
        let Ok(client) = self.connected() else {
            return;
        };
        let epoch = self.connection_epoch;
        loop {
            match self.call_subscribe_channel(&client, channel_id).await {
                Ok(()) => {
                    if self.connection_epoch == epoch {
                        self.directory.record_subscribed_channel(channel_id);
                    }
                    return;
                }
                Err(err) if is_permission_denied(&err) => {
                    if self.connection_epoch == epoch {
                        self.directory.mark_subscribe_denied(channel_id);
                    }
                    self.emit(SessionEvent::Log {
                        level: "debug".into(),
                        message: format!(
                            "channel {channel_id} subscription denied (2568); blacklisted for current permission scope"
                        ),
                    });
                    return;
                }
                Err(err) if is_subscribe_limit_exceeded(&err) => {
                    if self.connection_epoch != epoch {
                        return;
                    }
                    let protected = [self.self_channel_id, channel_id];
                    let Some(evicted) = self.directory.pop_evictable_channel(&protected) else {
                        self.emit(SessionEvent::Log {
                            level: "warn".into(),
                            message: format!(
                                "channel subscription limit reached for channel {channel_id} with no evictable channel: {err}"
                            ),
                        });
                        return;
                    };
                    if let Err(unsub_err) = self.call_unsubscribe_channel(&client, evicted).await {
                        self.emit(SessionEvent::Log {
                            level: "debug".into(),
                            message: format!(
                                "failed to unsubscribe evicted channel {evicted}: {unsub_err}"
                            ),
                        });
                    }
                    if self.connection_epoch != epoch {
                        return;
                    }
                }
                Err(err) => {
                    tracing::warn!(
                        target: "session",
                        channel_id,
                        code = tsclient_error_code(&err),
                        error = %err,
                        "failed to subscribe to channel"
                    );
                    return;
                }
            }
        }
    }

    async fn call_subscribe_channel(
        &mut self,
        client: &Client,
        channel_id: u64,
    ) -> Result<(), tsclient_rs::Error> {
        #[cfg(test)]
        if let Some(hook) = self.directory.test_subscribe_hook.as_mut() {
            return hook(SubscribeTestOp::Subscribe, channel_id);
        }
        tsclient_rs::subscribe_channel(client, channel_id).await
    }

    async fn call_unsubscribe_channel(
        &mut self,
        client: &Client,
        channel_id: u64,
    ) -> Result<(), tsclient_rs::Error> {
        #[cfg(test)]
        if let Some(hook) = self.directory.test_subscribe_hook.as_mut() {
            return hook(SubscribeTestOp::Unsubscribe, channel_id);
        }
        tsclient_rs::unsubscribe_channel(client, channel_id).await
    }

    async fn probe_whoami_rtt(&mut self, client: &Client) {
        if self.network_monitor.is_none() {
            return;
        }
        let started = Instant::now();
        let probe = tsclient_rs::who_am_i(client).await;
        let reached = matches!(&probe, Ok(_) | Err(tsclient_rs::Error::ServerError { .. }));
        self.record_network_probe(started, reached);
    }

    async fn read_channel_directory(
        &mut self,
        client: &Client,
        probe_whoami_on_skip: bool,
        bypass_live_view: bool,
    ) -> Result<Vec<ChannelInfo>, SessionError> {
        if !bypass_live_view && client.view_status() == tsclient_rs::ViewStatus::Live {
            let view_channels = client.channels();
            if !view_channels.is_empty() {
                if probe_whoami_on_skip {
                    self.probe_whoami_rtt(client).await;
                }
                return Ok(view_channels);
            }
        }

        if self.directory.channel_list_allowed() == Some(false) {
            if probe_whoami_on_skip {
                self.probe_whoami_rtt(client).await;
            }
            let view_channels = client.channels();
            if view_channels.is_empty() {
                return Err(SessionError::Protocol(
                    "channel directory is not ready".into(),
                ));
            }
            return Ok(view_channels);
        }

        // 复用已有目录请求采样，避免额外探测占用语音发送所在的 actor。
        let started = Instant::now();
        let result =
            tsclient_rs::list_channels(client, tsclient_rs::ChannelListOptions::default()).await;
        // 权限拒绝也是服务器的有效回复，不能当作网络丢失。
        let reached = matches!(&result, Ok(_) | Err(tsclient_rs::Error::ServerError { .. }));
        self.record_network_probe(started, reached);

        match result {
            Ok(channels) => {
                self.directory.set_channel_list_allowed(true);
                Ok(channels)
            }
            Err(err) => {
                if is_permission_denied(&err) {
                    self.directory.set_channel_list_allowed(false);
                    tracing::warn!(
                        target: "session",
                        code = "2568",
                        "server refused channellist; channel directory degrades to the restricted view"
                    );
                }
                let view_channels = client.channels();
                if view_channels.is_empty() {
                    return Err(protocol_error(err));
                }
                Ok(view_channels)
            }
        }
    }

    pub(super) async fn poll_snapshot(&mut self) {
        if !matches!(self.state, SessionState::Connected { .. }) {
            return;
        }
        if let Err(err) = self.refresh_snapshot(false).await {
            self.emit(SessionEvent::Log {
                level: "warn".into(),
                message: format!("failed to refresh channels or members: {err}"),
            });
        }
    }

    pub(super) async fn poll_fallback_snapshot(&mut self) {
        if !matches!(self.state, SessionState::Connected { .. }) {
            return;
        }
        if let Err(err) = self.refresh_snapshot_inner(false, true).await {
            self.emit(SessionEvent::Log {
                level: "warn".into(),
                message: format!("failed to reconcile channels or members: {err}"),
            });
        }
    }

    fn live_view_channels(&self) -> Option<Vec<ChannelView>> {
        let client = self.client.as_ref()?;
        if client.view_status() != tsclient_rs::ViewStatus::Live {
            return None;
        }
        let raw = client.channels();
        if raw.is_empty() {
            return None;
        }
        let (prev_channels, _) = self.directory.snapshot_slices();
        let incoming: Vec<ChannelView> = raw.into_iter().map(channel_view).collect();
        Some(merge_channels(incoming, prev_channels))
    }

    pub(super) fn handle_channel_created(&mut self, event: tsclient_rs::ChannelCreatedEvent) {
        if self.directory.snapshot_clone().is_none() {
            return;
        }
        let next_channels = if let Some(channels) = self.live_view_channels() {
            channels
        } else {
            let mut channels = self.directory.snapshot_slices().0.to_vec();
            let row = channel_view(event.channel);
            upsert_channel_relinked(&mut channels, row);
            order_channels(channels)
        };
        if let Some(emitted) = self.directory.commit_channels_only(next_channels) {
            self.emit_ui_channels(emitted, false);
        }
    }

    pub(super) fn handle_channel_edited(&mut self, event: tsclient_rs::ChannelEditedEvent) {
        if event.channel_id == self.self_channel_id {
            let codec_changed = event.changes.codec.value().copied();
            let quality_changed = event.changes.codec_quality.value().copied();
            let current_codec = event.current.as_ref().and_then(|c| c.codec);
            let current_quality = event.current.as_ref().and_then(|c| c.codec_quality);
            if codec_changed.is_some()
                || quality_changed.is_some()
                || current_codec.is_some()
                || current_quality.is_some()
            {
                let next_codec = codec_changed
                    .or(current_codec)
                    .unwrap_or(self.current_codec);
                let next_quality = quality_changed
                    .or(current_quality)
                    .or(self.current_codec_quality);
                self.apply_channel_codec(Some(next_codec), next_quality);
            }
        }
        if self.directory.snapshot_clone().is_none() {
            return;
        }
        let force_self_rename = event.channel_id == self.self_channel_id
            && event.changes.name.is_some()
            && self.power.is_deep_sleep();
        let next_channels = if let Some(channels) = self.live_view_channels() {
            channels
        } else {
            let mut channels = self.directory.snapshot_slices().0.to_vec();
            match event.current {
                Some(current) => {
                    let mut row = channel_view(current);
                    if let Some(existing) = channels.iter_mut().find(|ch| ch.id == event.channel_id)
                    {
                        if event.changes.password_protected.is_unchanged() {
                            row.password_protected =
                                row.password_protected.or(existing.password_protected);
                        }
                        if event.changes.description.is_unchanged()
                            && event.changes.topic.is_unchanged()
                            && row.description.is_empty()
                            && !existing.description.is_empty()
                        {
                            row.description = existing.description.clone();
                        }
                        *existing = row;
                    } else {
                        channels.push(row);
                    }
                }
                None => {
                    if let Some(existing) = channels.iter_mut().find(|ch| ch.id == event.channel_id)
                    {
                        apply_channel_changes_to_view(existing, &event.changes);
                    } else {
                        return;
                    }
                }
            }
            order_channels(channels)
        };
        if let Some(emitted) = self.directory.commit_channels_only(next_channels) {
            self.emit_ui_channels(emitted, force_self_rename);
        }
    }

    pub(super) fn handle_channel_moved(&mut self, event: tsclient_rs::ChannelMovedEvent) {
        if self.directory.snapshot_clone().is_none() {
            return;
        }
        let next_channels = if let Some(channels) = self.live_view_channels() {
            channels
        } else {
            let mut channels = self.directory.snapshot_slices().0.to_vec();
            if !move_channel_relinked(
                &mut channels,
                event.channel_id,
                event.parent_id,
                event.order,
            ) {
                return;
            }
            order_channels(channels)
        };
        if let Some(emitted) = self.directory.commit_channels_only(next_channels) {
            self.emit_ui_channels(emitted, false);
        }
    }

    pub(super) fn handle_channel_deleted(&mut self, event: tsclient_rs::ChannelDeletedEvent) {
        let live_channels = self.live_view_channels();
        let (removed_ids, emitted) = self
            .directory
            .remove_channel_subtree(event.channel_id, live_channels);
        self.emit_ui_channel_descriptions_invalidated(removed_ids);
        if let Some(channels) = emitted {
            self.emit_ui_channels(channels, false);
        }
    }

    pub(super) fn handle_channel_description_changed(&mut self, channel_id: u64) {
        self.emit_ui_channel_descriptions_invalidated(vec![channel_id]);
    }

    pub(super) async fn handle_channel_password_changed(&mut self, channel_id: u64) {
        self.media.clear_channel_password(channel_id);
        let Some(client) = self.client.clone() else {
            return;
        };
        let epoch = self.connection_epoch;
        let found = match self.lookup_channel_info(&client, channel_id).await {
            Ok(found) => found,
            Err(err) => {
                tracing::debug!(
                    target: "session",
                    channel_id,
                    error = %err,
                    "failed to query channelinfo after password change"
                );
                return;
            }
        };
        if self.connection_epoch != epoch || self.directory.snapshot_clone().is_none() {
            return;
        }
        let Some(updated) = found.channel else {
            return;
        };
        let mut channels = self.directory.snapshot_slices().0.to_vec();
        if let Some(existing) = channels.iter_mut().find(|ch| ch.id == channel_id) {
            existing.password_protected = updated.password_protected;
        } else {
            return;
        }
        if let Some(emitted) = self.directory.commit_channels_only(channels) {
            self.emit_ui_channels(emitted, false);
        }
    }

    pub(super) async fn on_self_moved(&mut self, channel_id: u64) -> bool {
        if self.self_channel_id == channel_id {
            return self.ensure_self_channel_known_to_ui(channel_id, None).await;
        }
        let epoch = self.connection_epoch;
        self.directory.reset_on_channel_change();
        self.power.reset_on_channel_change();
        let (mut codec, mut codec_quality) = self
            .client
            .as_ref()
            .and_then(|client| client.channel(channel_id))
            .map(|channel| (channel.codec, channel.codec_quality))
            .unwrap_or((None, None));
        let mut fetched_channel = None;
        if codec.is_none()
            && channel_id != 0
            && let Some(client) = self.client.clone()
        {
            match self.lookup_channel_info(&client, channel_id).await {
                Ok(found) => {
                    if self.connection_epoch != epoch {
                        return false;
                    }
                    codec = found.codec;
                    codec_quality = codec_quality.or(found.codec_quality);
                    fetched_channel = found.channel;
                }
                Err(err) => self.emit(SessionEvent::Log {
                    level: "warn".into(),
                    message: format!("failed to read codec for channel {channel_id}: {err}"),
                }),
            }
        }
        self.apply_self_channel(channel_id, codec, codec_quality);
        if !self.directory.subscribed_all_channels() && channel_id != 0 {
            self.ensure_channel_subscribed(channel_id).await;
            if self.connection_epoch != epoch {
                return false;
            }
        }
        let snapshot_emitted = self
            .ensure_self_channel_known_to_ui(channel_id, fetched_channel)
            .await;
        if self.connection_epoch != epoch {
            return false;
        }
        if channel_id != 0 {
            self.open_protocol_self_moved(channel_id);
        }
        snapshot_emitted
    }

    pub(super) fn handle_view_snapshot(
        &mut self,
        channels: Vec<ChannelInfo>,
        clients: Vec<ClientInfo>,
    ) {
        self.sync_avatar_hashes_from_clients(&clients);
        let mut snapshot_self_channel = None;
        if let Some(self_id) = self.self_client_id
            && let Some(me) = clients.iter().find(|c| c.id == self_id)
        {
            if let Some(ref server_groups) = me.server_groups {
                self.directory.sync_self_server_groups(server_groups);
            }
            if me.channel_id != 0 {
                snapshot_self_channel = Some(me.channel_id);
            }
        }
        let audio_for = |cid: u64| {
            channels
                .iter()
                .find(|channel| channel.id == cid)
                .map(|channel| (channel.codec, channel.codec_quality))
                .unwrap_or((None, None))
        };
        let (pending_self_codec, pending_self_quality) = if self.self_channel_id == 0 {
            snapshot_self_channel
                .map(&audio_for)
                .unwrap_or((None, None))
        } else {
            audio_for(self.self_channel_id)
        };
        let incoming_channels: Vec<ChannelView> = channels.into_iter().map(channel_view).collect();
        let incoming_clients: Vec<ClientView> = clients.into_iter().map(ClientView::from).collect();
        let (channels, clients) =
            self.prepare_merged_snapshot(Some(incoming_channels), Some((incoming_clients, true)));
        if self.self_channel_id == 0
            && let Some(channel_id) = snapshot_self_channel
        {
            self.apply_self_channel(channel_id, pending_self_codec, pending_self_quality);
        } else if self.self_channel_id != 0
            && let Some(codec) = pending_self_codec
            && (codec != self.current_codec || pending_self_quality != self.current_codec_quality)
        {
            self.apply_channel_codec(Some(codec), pending_self_quality);
        }
        if self.directory.take_first_live_view() {
            tracing::info!(
                target: "session",
                channels = channels.len(),
                clients = clients.len(),
                "directory view is live"
            );
        }
        self.commit_snapshot(channels, clients, false);
    }

    fn prepare_merged_snapshot(
        &mut self,
        incoming_channels: Option<Vec<ChannelView>>,
        incoming_clients: Option<(Vec<ClientView>, bool)>,
    ) -> (Vec<ChannelView>, Vec<ClientView>) {
        let (prev_channels, prev_clients) = self.directory.snapshot_slices();

        let (channels, prev_clients) = match incoming_channels {
            Some(raw_channels) => {
                let merged_channels = merge_channels(raw_channels, prev_channels);
                (merged_channels, prev_clients.to_vec())
            }
            None => (prev_channels.to_vec(), prev_clients.to_vec()),
        };
        let mut clients = match incoming_clients {
            Some((raw_clients, from_directory_only)) => {
                let prune_departed = self.directory.should_prune_departed(from_directory_only);
                merge_clients(
                    raw_clients,
                    &prev_clients,
                    prune_departed,
                    self.self_channel_id,
                )
            }
            None => prev_clients,
        };
        // TS6 服务器推给自己的行永远缺频道，用会话状态补齐后再统一补充身份信息。
        self.patch_self_row(&mut clients);
        self.enrich_clients(&mut clients);
        sort_clients(&mut clients);
        (channels, clients)
    }

    pub(super) fn commit_snapshot(
        &mut self,
        channels: Vec<ChannelView>,
        clients: Vec<ClientView>,
        force: bool,
    ) {
        self.open_protocol_sync_peers(&clients);
        self.sync_client_channels_from_snapshot(&clients);
        let commit = self
            .directory
            .commit_snapshot(channels, clients, force, self.self_client_id);
        if let Some(uid) = commit.self_uid {
            self.self_uid = Some(uid);
        }
        match commit.emitted {
            Some(SnapshotDiff::Full(channels, clients)) => {
                self.emit_ui_snapshot(channels, clients, force);
            }
            Some(SnapshotDiff::ChannelsOnly(channels)) => {
                self.emit_ui_channels(channels, force);
            }
            None => {}
        }
        self.sync_priority_speakers();
        self.sync_streams_view();
    }

    pub(super) async fn lookup_channel_info(
        &self,
        client: &Client,
        channel_id: u64,
    ) -> Result<ChannelInfoLookup, SessionError> {
        #[cfg(test)]
        if let Some(found) = self.directory.take_test_channel_info(channel_id) {
            return Ok(found);
        }
        fetch_channel_info(client, channel_id).await
    }
}

fn upsert_channel_relinked(channels: &mut Vec<ChannelView>, row: ChannelView) {
    if let Some(existing) = channels.iter_mut().find(|ch| ch.id == row.id) {
        *existing = row;
        return;
    }
    for sibling in channels.iter_mut() {
        if sibling.parent_id == row.parent_id && sibling.order == row.order {
            sibling.order = Some(row.id);
        }
    }
    channels.push(row);
}

fn move_channel_relinked(
    channels: &mut [ChannelView],
    channel_id: u64,
    new_parent_id: u64,
    new_order: u64,
) -> bool {
    let Some(idx) = channels.iter().position(|ch| ch.id == channel_id) else {
        return false;
    };
    let old_parent_id = channels[idx].parent_id;
    let old_order = channels[idx].order;
    for sibling in channels.iter_mut() {
        if sibling.id != channel_id
            && sibling.parent_id == old_parent_id
            && sibling.order == Some(channel_id)
        {
            sibling.order = old_order;
        }
    }
    for sibling in channels.iter_mut() {
        if sibling.id != channel_id
            && sibling.parent_id == new_parent_id
            && sibling.order == Some(new_order)
        {
            sibling.order = Some(channel_id);
        }
    }
    channels[idx].parent_id = new_parent_id;
    channels[idx].order = Some(new_order);
    true
}

fn is_permission_denied(err: &tsclient_rs::Error) -> bool {
    matches!(err, tsclient_rs::Error::ServerError { id, .. } if id == "2568")
}

fn is_subscribe_limit_exceeded(err: &tsclient_rs::Error) -> bool {
    match err {
        tsclient_rs::Error::ServerError {
            id, server_message, ..
        } => {
            matches!(id.as_str(), "3331" | "3332" | "786") || {
                let lower = server_message.to_ascii_lowercase();
                lower.contains("max") && lower.contains("subscrib")
            }
        }
        _ => false,
    }
}

#[derive(Clone)]
pub(super) struct ChannelInfoLookup {
    pub(super) codec: Option<i32>,
    pub(super) codec_quality: Option<i32>,
    pub(super) channel: Option<ChannelView>,
}

pub(super) async fn fetch_channel_info(
    client: &Client,
    channel_id: u64,
) -> Result<ChannelInfoLookup, SessionError> {
    let info = client
        .get_channel_info(channel_id)
        .await
        .map_err(protocol_error)?;
    let codec = info.codec;
    let codec_quality = info.codec_quality;
    let channel = (!info.name.is_empty()).then(|| channel_view(info));
    Ok(ChannelInfoLookup {
        codec,
        codec_quality,
        channel,
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::actor::test_support::*;

    fn channel_info(id: u64, parent_id: u64, order: u64, name: &str) -> ChannelInfo {
        ChannelInfo {
            id,
            parent_id,
            order,
            name: name.to_string(),
            ..ChannelInfo::default()
        }
    }

    #[test]
    fn directory_snapshot_merges_channels_codecs_and_skips_unchanged_diff() {
        let mut actor = audio_actor();
        actor.self_client_id = Some(1);
        actor.self_channel_id = 5;
        actor.directory.subscribed_all_channels = true;
        actor.open_protocol.on_connected(1, 5, Instant::now());
        actor.open_protocol.on_plugin_command(
            &PluginCommandEvent {
                name: tsclient_rs::open_protocol::IDENTITY_PLUGIN.into(),
                data: serde_json::json!({
                    "v": 1,
                    "action": "announce_ack",
                    "client_type": "flspeak",
                    "app_name": "FlSpeak",
                    "app_version": "0.1.12",
                    "capabilities": ["chat"],
                })
                .to_string(),
                invoker_id: 2,
                invoker_name: "Peer".into(),
                invoker_uid: "peer-uid".into(),
            },
            None,
            Instant::now(),
        );
        actor.directory.last_snapshot = Some((
            vec![
                ChannelView {
                    icon_id: Some(77),
                    id: 5,
                    parent_id: 0,
                    order: Some(0),
                    name: "Lobby".into(),
                    description: String::new(),
                    max_clients: Some(12),
                    max_clients_limited: Some(true),
                    password_protected: Some(true),
                },
                ChannelView {
                    icon_id: None,
                    id: 99,
                    parent_id: 0,
                    order: Some(5),
                    name: "Deleted".into(),
                    description: String::new(),
                    max_clients: None,
                    max_clients_limited: None,
                    password_protected: None,
                },
            ],
            vec![
                ClientView {
                    id: 1,
                    nickname: "Self".into(),
                    uid: "self-uid".into(),
                    channel_id: 5,
                    client_type: ClientType::FlSpeak,
                    app_name: Some("FlSpeak".into()),
                    app_version: Some(env!("CARGO_PKG_VERSION").into()),
                    ..ClientView::default()
                },
                ClientView {
                    id: 2,
                    nickname: "Peer".into(),
                    uid: "peer-uid".into(),
                    channel_id: 5,
                    input_muted: Some(false),
                    output_muted: Some(false),
                    away: Some(false),
                    client_type: ClientType::FlSpeak,
                    app_name: Some("FlSpeak".into()),
                    app_version: Some("0.1.12".into()),
                    capabilities: vec!["chat".into()],
                    ..ClientView::default()
                },
            ],
        ));
        let mut events = actor.events.subscribe();

        // 等价的 ViewStore 快照（保留既有图标；TS6 自身 cid=0）：合并后仅频道 99 被删触发一次通道列表更新。
        let lobby_with_icon = ChannelInfo {
            icon_id: Some(77),
            ..channel_info(5, 0, 0, "Lobby")
        };
        actor.handle_view_snapshot(
            vec![lobby_with_icon.clone()],
            vec![
                ClientInfo {
                    uid: Some("self-uid".into()),
                    ..client_info(1, 0, "Self")
                },
                ClientInfo {
                    uid: Some("peer-uid".into()),
                    input_muted: Some(false),
                    output_muted: Some(false),
                    away: Some(false),
                    ..client_info(2, 5, "Peer")
                },
            ],
        );
        assert!(events.try_recv().is_ok());

        // 再次推送完全相同的快照，命中 Diff 跳过广播。
        actor.handle_view_snapshot(
            vec![lobby_with_icon],
            vec![
                ClientInfo {
                    uid: Some("self-uid".into()),
                    ..client_info(1, 0, "Self")
                },
                ClientInfo {
                    uid: Some("peer-uid".into()),
                    input_muted: Some(false),
                    output_muted: Some(false),
                    away: Some(false),
                    ..client_info(2, 5, "Peer")
                },
            ],
        );
        assert!(events.try_recv().is_err());

        // 频道改名 + 新建频道 + 明确保留图标与既有元数据 + 保留 peer identity。
        actor.handle_view_snapshot(
            vec![
                ChannelInfo {
                    icon_id: Some(77),
                    ..channel_info(5, 0, 0, "Main Lobby")
                },
                ChannelInfo {
                    codec: Some(5),
                    password_protected: Some(true),
                    ..channel_info(8, 5, 0, "Sub")
                },
            ],
            vec![
                ClientInfo {
                    uid: Some("self-uid".into()),
                    ..client_info(1, 0, "Self")
                },
                ClientInfo {
                    uid: Some("peer-uid".into()),
                    input_muted: Some(true),
                    ..client_info(2, 5, "Peer")
                },
            ],
        );
        let Some(SessionEvent::Snapshot { channels, clients }) = events.try_recv().ok() else {
            panic!("expected Snapshot event after real change");
        };
        assert_eq!(channels.len(), 2);
        assert_eq!(channels[0].name, "Main Lobby");
        assert_eq!(channels[0].icon_id, Some(77));
        assert_eq!(channels[0].max_clients, Some(12));
        assert_eq!(channels[0].max_clients_limited, Some(true));
        assert_eq!(channels[0].password_protected, Some(true));
        assert_eq!(channels[1].id, 8);
        assert_eq!(channels[1].password_protected, Some(true));
        let self_row = clients.iter().find(|c| c.id == 1).unwrap();
        assert_eq!(self_row.channel_id, 5);
        let peer_row = clients.iter().find(|c| c.id == 2).unwrap();
        assert_eq!(peer_row.input_muted, Some(true));
        assert_eq!(peer_row.app_name.as_deref(), Some("FlSpeak"));
    }

    #[test]
    fn directory_snapshot_preserves_unsubscribed_channels_only_when_clientlist_active() {
        let mut actor = audio_actor();
        actor.self_client_id = Some(1);
        actor.self_channel_id = 5;
        actor.directory.subscribed_all_channels = false;
        actor.directory.client_list_allowed = Some(true);
        actor.directory.last_snapshot = Some((
            vec![
                ChannelView {
                    icon_id: None,
                    id: 5,
                    parent_id: 0,
                    order: Some(0),
                    name: "Current".into(),
                    description: String::new(),
                    max_clients: None,
                    max_clients_limited: None,
                    password_protected: None,
                },
                ChannelView {
                    icon_id: None,
                    id: 9,
                    parent_id: 0,
                    order: Some(5),
                    name: "Other".into(),
                    description: String::new(),
                    max_clients: None,
                    max_clients_limited: None,
                    password_protected: None,
                },
            ],
            vec![
                ClientView::from(client_info(1, 5, "Self")),
                ClientView::from(client_info(2, 5, "LeftCurrent")),
                ClientView::from(client_info(3, 9, "UnsubscribedPeer")),
            ],
        ));

        // channelsubscribeall 失败但 clientlist 可用时：当前频道离场者裁剪，未订阅频道成员保留。
        actor.handle_view_snapshot(
            vec![
                channel_info(5, 0, 0, "Current"),
                channel_info(9, 0, 5, "Other"),
            ],
            vec![client_info(1, 5, "Self")],
        );
        let (_, clients) = actor.directory.last_snapshot.as_ref().unwrap();
        assert_eq!(clients.iter().map(|c| c.id).collect::<Vec<_>>(), vec![1, 3]);

        // 当 clientlist 被禁用时，按目录快照裁剪所有不在快照里的成员。
        actor.directory.client_list_allowed = Some(false);
        actor.handle_view_snapshot(
            vec![
                channel_info(5, 0, 0, "Current"),
                channel_info(9, 0, 5, "Other"),
            ],
            vec![client_info(1, 5, "Self")],
        );
        let (_, clients) = actor.directory.last_snapshot.as_ref().unwrap();
        assert_eq!(clients.iter().map(|c| c.id).collect::<Vec<_>>(), vec![1]);
    }

    struct SelectiveErrorMiddleware {
        calls: Arc<std::sync::Mutex<Vec<String>>>,
        deny_prefixes: Vec<&'static str>,
    }

    impl tsclient_rs::CommandMiddleware for SelectiveErrorMiddleware {
        fn wrap(&self, _: TestCommandHandler) -> TestCommandHandler {
            let calls = Arc::clone(&self.calls);
            let deny_prefixes = self.deny_prefixes.clone();
            Arc::new(move |command| {
                calls.lock().unwrap().push(command.clone());
                let denied = deny_prefixes
                    .iter()
                    .any(|prefix| command.starts_with(prefix));
                Box::pin(async move {
                    if denied {
                        Err(tsclient_rs::Error::ServerError {
                            id: "2568".into(),
                            server_message: "insufficient client permissions".into(),
                            extra_message: None,
                        })
                    } else {
                        // 用 ServerError 模拟服务器已应答但无数据行的探针，避免 5s 超时等待。
                        Err(tsclient_rs::Error::ServerError {
                            id: "0".into(),
                            server_message: "ok".into(),
                            extra_message: None,
                        })
                    }
                })
            })
        }
    }

    #[tokio::test]
    async fn permission_flags_skip_repeated_2568_queries_and_whoami_keeps_rtt_alive() {
        tokio::task::LocalSet::new()
            .run_until(async {
                let calls = Arc::new(std::sync::Mutex::new(Vec::new()));
                let client = Client::new(
                    tsclient_rs::generateIdentity(0),
                    "127.0.0.1:9987".into(),
                    "test".into(),
                    tsclient_rs::ClientOptions {
                        command_middleware: vec![Box::new(SelectiveErrorMiddleware {
                            calls: Arc::clone(&calls),
                            deny_prefixes: vec!["channellist ", "clientlist "],
                        })],
                        ..Default::default()
                    },
                );
                client.mark_connected();
                let mut actor = audio_actor();
                actor.client = Some(Arc::new(client));
                actor.self_client_id = Some(1);
                actor.network_monitor = Some(crate::network::NetworkMonitor::new());
                let mut events = actor.events.subscribe();

                // 首次拉取：channellist 与 clientlist 均被 2568 拒绝并独立标为 Some(false)。
                let client_ref = actor.client.clone().unwrap();
                let _ = actor.read_channel_directory(&client_ref, true, false).await;
                let _ = actor.read_clients(&client_ref).await;
                assert_eq!(actor.directory.channel_list_allowed, Some(false));
                assert_eq!(actor.directory.client_list_allowed, Some(false));

                // 清空记录，第二次轮询应跳过 channellist/clientlist，改用 whoami 测 RTT。
                calls.lock().unwrap().clear();
                let _ = actor.read_channel_directory(&client_ref, true, false).await;
                let _ = actor.read_clients(&client_ref).await;
                let second_round = calls.lock().unwrap().clone();
                assert_eq!(second_round.len(), 1);
                assert!(second_round[0].starts_with("whoami"));

                let mut network_events = Vec::new();
                let mut warn_logs = Vec::new();
                while let Ok(ev) = events.try_recv() {
                    match ev {
                        SessionEvent::Network(t) => network_events.push(t),
                        SessionEvent::Log { level, message } if level == "warn" => {
                            warn_logs.push(message);
                        }
                        _ => {}
                    }
                }
                assert!(warn_logs.is_empty());
                assert_eq!(network_events.len(), 2);
                assert_eq!(network_events[1].probes_sent, 2);
                assert_eq!(network_events[1].probes_failed, 0);
                assert!(network_events[1].round_trip_ms.is_some());
            })
            .await;
    }

    #[test]
    fn snapshot_avatar_sync_folds_clones_and_keeps_some_hash() {
        let mut actor = audio_actor();
        actor.active_server_id = Some("a.example:9987".into());
        let mut events = actor.events.subscribe();

        actor.handle_view_snapshot(
            Vec::new(),
            vec![
                ClientInfo {
                    uid: Some("shared-uid".into()),
                    avatar_hash: None,
                    ..client_info(2, 5, "CloneA")
                },
                ClientInfo {
                    uid: Some("shared-uid".into()),
                    avatar_hash: Some("clone_hash".into()),
                    ..client_info(3, 5, "CloneB")
                },
            ],
        );

        assert_eq!(
            actor.media.avatar_hash("shared-uid"),
            Some(&Some("clone_hash".to_string()))
        );
        assert!(matches!(
            events.try_recv(),
            Ok(SessionEvent::Snapshot { .. })
        ));
        assert!(events.try_recv().is_err());
    }

    #[test]
    fn directory_state_reset_on_disconnect_and_channel_change() {
        let mut state = DirectoryState::default();
        state.set_snapshot_for_test(
            Vec::new(),
            vec![ClientView::from(client_info(1, 5, "Self"))],
        );
        state.insert_known_client_for_test(ClientView::from(client_info(1, 5, "Self")));
        state.set_channel_list_allowed(false);
        state.set_client_list_allowed(false);
        state.set_subscribed_all_channels(true);
        state.set_self_server_groups(&[6]);

        state.reset_on_channel_change();
        assert_eq!(state.channel_list_allowed(), None);
        assert_eq!(state.client_list_allowed(), None);
        assert!(state.last_snapshot.is_some());
        assert!(!state.known_clients.is_empty());
        assert!(state.subscribed_all_channels());
        assert_eq!(state.self_server_groups(), &[6]);

        state.reset_on_disconnect();
        assert!(state.last_snapshot.is_none());
        assert!(state.known_clients.is_empty());
        assert_eq!(state.channel_list_allowed(), None);
        assert_eq!(state.client_list_allowed(), None);
        assert!(!state.subscribed_all_channels());
        assert!(state.self_server_groups().is_empty());
    }

    #[test]
    fn directory_state_disconnect_and_deep_sleep_reclaim_idle_heap_capacity() {
        let mut state = DirectoryState::default();
        for id in 1..=64_i32 {
            state.insert_known_client_for_test(ClientView::from(client_info(
                id,
                5,
                &format!("Peer{id}"),
            )));
        }
        for cid in 10..=73_u64 {
            state.record_subscribed_channel(cid);
            state.mark_subscribe_denied(cid + 100);
        }
        let groups: Vec<u64> = (1..=64_u64).collect();
        state.set_self_server_groups(&groups);

        assert!(state.known_clients.capacity() >= 64);
        assert!(state.subscribed_channels.capacity() >= 64);
        assert!(state.denied_subscribe_channels.capacity() >= 64);
        assert!(state.self_server_groups.capacity() >= 64);

        state.reset_on_disconnect();
        assert_eq!(state.known_clients.capacity(), 0);
        assert_eq!(state.subscribed_channels.capacity(), 0);
        assert_eq!(state.denied_subscribe_channels.capacity(), 0);
        assert_eq!(state.self_server_groups.capacity(), 0);

        // 切为全服订阅并模拟深休眠：空闲已清空容器释放堆容量，活跃成员与权限组完整保留。
        for id in 1..=32_i32 {
            state.insert_known_client_for_test(ClientView::from(client_info(
                id,
                5,
                &format!("Online{id}"),
            )));
        }
        state.set_self_server_groups(&[6, 9]);
        for cid in 100..=163_u64 {
            state.record_subscribed_channel(cid);
            state.mark_subscribe_denied(cid + 1000);
        }
        state.set_subscribed_all_channels(true);
        assert_eq!(state.subscribed_channels.capacity(), 0);
        assert_eq!(state.denied_subscribe_channels.capacity(), 0);

        // 手动清空一次权限黑名单模拟权限刷新后的空容积，进入深休眠应一并回收。
        state.mark_subscribe_denied(999);
        state.reset_permissions();
        assert!(state.denied_subscribe_channels.capacity() > 0);
        state.shrink_idle_on_deep_sleep();
        assert_eq!(state.denied_subscribe_channels.capacity(), 0);
        assert_eq!(state.known_clients.len(), 32);
        assert_eq!(state.self_server_groups(), &[6, 9]);
    }

    #[test]
    fn directory_state_server_groups_normalization_and_conditional_reset() {
        let mut state = DirectoryState::default();
        state.set_channel_list_allowed(false);
        state.set_client_list_allowed(false);

        assert!(state.sync_self_server_groups(&[8, 0, 6, 8]));
        assert_eq!(state.self_server_groups(), &[6, 8]);
        assert_eq!(state.channel_list_allowed(), None);

        state.set_channel_list_allowed(false);
        state.set_client_list_allowed(false);
        assert!(!state.sync_self_server_groups(&[8, 6]));
        assert_eq!(state.channel_list_allowed(), Some(false));
        assert_eq!(state.client_list_allowed(), Some(false));

        assert!(state.sync_self_server_groups(&[6, 7, 8]));
        assert_eq!(state.channel_list_allowed(), None);
        assert_eq!(state.client_list_allowed(), None);
    }

    #[test]
    fn directory_state_snapshot_commit_client_cache_and_prune_matrix() {
        let mut state = DirectoryState::default();
        let mut self_client = ClientView::from(client_info(1, 5, "Self"));
        self_client.uid = "self-uid".into();
        let mut peer_client = ClientView::from(client_info(3, 5, "Peer3"));
        peer_client.uid = "peer3-uid".into();

        let commit = state.commit_snapshot(Vec::new(), vec![self_client.clone()], false, Some(1));
        assert!(commit.emitted.is_some());
        assert_eq!(commit.self_uid.as_deref(), Some("self-uid"));

        let commit_dup =
            state.commit_snapshot(Vec::new(), vec![self_client.clone()], false, Some(1));
        assert!(commit_dup.emitted.is_none());

        let commit_forced = state.commit_snapshot(Vec::new(), vec![self_client], true, Some(1));
        assert!(commit_forced.emitted.is_some());

        state.upsert_client(peer_client);
        let mut mid_client = ClientView::from(client_info(2, 5, "Peer2"));
        mid_client.uid = "peer2-uid".into();
        state.upsert_client(mid_client);
        let (_, clients) = state.snapshot_slices();
        // 统一排序：talk_power 降序 -> 昵称不区分大小写升序 -> id 升序。
        assert_eq!(
            clients.iter().map(|c| c.id).collect::<Vec<_>>(),
            vec![2, 3, 1]
        );

        // 提升 Self 的 talk_power 后应立刻排到首位。
        let mut boosted_self = state.known_client_row(1).unwrap();
        boosted_self.talk_power = 75;
        state.update_existing_client(boosted_self);
        let (_, clients) = state.snapshot_slices();
        assert_eq!(
            clients.iter().map(|c| c.id).collect::<Vec<_>>(),
            vec![1, 2, 3]
        );

        // 语音标志与硬件状态更新不改变 channel_id（移动由 ClientMoved 单独驱动）。
        state.update_client_flags(
            1,
            ClientFlagsPatch {
                input_muted: Some(true),
                output_muted: None,
                has_input_hardware: Some(true),
                has_output_hardware: Some(false),
                away: None,
                away_message: None,
            },
        );
        assert_eq!(state.snapshot_client_channel(1), Some(5));
        assert_eq!(
            state.known_client_row(1).and_then(|c| c.input_muted),
            Some(true)
        );
        assert_eq!(
            state.known_client_row(1).and_then(|c| c.has_input_hardware),
            Some(true)
        );
        assert_eq!(
            state
                .known_client_row(1)
                .and_then(|c| c.has_output_hardware),
            Some(false)
        );

        state.update_client_flags(
            2,
            ClientFlagsPatch {
                input_muted: None,
                output_muted: Some(true),
                has_input_hardware: None,
                has_output_hardware: None,
                away: Some(true),
                away_message: Some(&"brb".to_string()),
            },
        );
        assert_eq!(state.snapshot_client_channel(2), Some(5));
        assert_eq!(
            state.find_client_uid_by_u64(2).as_deref(),
            Some("peer2-uid")
        );

        state.remove_client(2);
        assert!(state.known_client_row(2).is_none());

        assert!(state.should_prune_departed(false));
        assert!(!state.should_prune_departed(true));
        state.set_subscribed_all_channels(true);
        assert!(state.should_prune_departed(true));
        state.set_subscribed_all_channels(false);
        state.set_client_list_allowed(false);
        assert!(state.should_prune_departed(true));
    }

    #[tokio::test]
    async fn on_demand_channel_subscription_handles_lru_eviction_and_2568_blacklist() {
        tokio::task::LocalSet::new()
            .run_until(async {
                let mut actor = audio_actor();
                let client = Client::new(
                    tsclient_rs::generateIdentity(0),
                    "127.0.0.1:9987".into(),
                    "Self".into(),
                    tsclient_rs::ClientOptions::default(),
                );
                client.mark_connected();
                actor.client = Some(Arc::new(client));
                actor.self_channel_id = 5;
                actor.directory.set_subscribed_all_channels(false);

                // 容量上限为 2（频道 5 当前所在 + 1 个非当前频道），频道 99 无权订阅（2568）。
                let ops = Arc::new(std::sync::Mutex::new(Vec::<(SubscribeTestOp, u64)>::new()));
                let active = Arc::new(std::sync::Mutex::new(Vec::<u64>::new()));
                let ops_hook = Arc::clone(&ops);
                let active_hook = Arc::clone(&active);
                actor.directory.test_subscribe_hook = Some(Box::new(move |op, cid| {
                    ops_hook.lock().unwrap().push((op, cid));
                    let mut live = active_hook.lock().unwrap();
                    match op {
                        SubscribeTestOp::Subscribe => {
                            if cid == 99 {
                                return Err(tsclient_rs::Error::ServerError {
                                    id: "2568".into(),
                                    server_message: "insufficient client permissions".into(),
                                    extra_message: None,
                                });
                            }
                            if !live.contains(&cid) && live.len() >= 2 {
                                return Err(tsclient_rs::Error::ServerError {
                                    id: "3331".into(),
                                    server_message: "max channel subscriptions reached".into(),
                                    extra_message: None,
                                });
                            }
                            if !live.contains(&cid) {
                                live.push(cid);
                            }
                            Ok(())
                        }
                        SubscribeTestOp::Unsubscribe => {
                            live.retain(|&id| id != cid);
                            Ok(())
                        }
                    }
                }));

                // 订阅当前频道 5 与频道 10，均成功；重复订阅频道 10 命中 LRU 缓存不发请求。
                actor.ensure_channel_subscribed(5).await;
                actor.ensure_channel_subscribed(10).await;
                actor.ensure_channel_subscribed(10).await;
                assert_eq!(
                    ops.lock().unwrap().as_slice(),
                    &[
                        (SubscribeTestOp::Subscribe, 5),
                        (SubscribeTestOp::Subscribe, 10),
                    ]
                );

                // 订阅频道 99 遇 2568 加入黑名单；再次请求静默跳过不重发。
                actor.ensure_channel_subscribed(99).await;
                actor.ensure_channel_subscribed(99).await;
                assert!(actor.directory.is_subscribe_denied(99));
                assert_eq!(
                    ops.lock()
                        .unwrap()
                        .iter()
                        .filter(|&&(op, cid)| op == SubscribeTestOp::Subscribe && cid == 99)
                        .count(),
                    1
                );

                // 订阅频道 20 触发 3331 上限：保护当前频道 5，淘汰最早的非当前频道 10 后重试成功。
                ops.lock().unwrap().clear();
                actor.ensure_channel_subscribed(20).await;
                assert_eq!(
                    ops.lock().unwrap().as_slice(),
                    &[
                        (SubscribeTestOp::Subscribe, 20),
                        (SubscribeTestOp::Unsubscribe, 10),
                        (SubscribeTestOp::Subscribe, 20),
                    ]
                );
                assert_eq!(active.lock().unwrap().as_slice(), &[5, 20]);
                assert_eq!(actor.directory.subscribed_channels(), vec![5, 20]);

                // 收到服务端 ChannelUnsubscribed 信号后移出本地订阅队列。
                actor
                    .handle_signal(SessionSignal::ChannelUnsubscribed {
                        epoch: actor.connection_epoch,
                        channel_id: 20,
                    })
                    .await;
                assert_eq!(actor.directory.subscribed_channels(), vec![5]);
                assert!(!actor.directory.touch_subscribed_channel(20));

                // 权限变更清空黑名单后允许重新尝试订阅 99。
                actor.directory.reset_permissions();
                assert!(!actor.directory.is_subscribe_denied(99));
            })
            .await;
    }

    #[tokio::test]
    async fn subscribe_all_channels_falls_back_on_2568_and_limit_errors() {
        tokio::task::LocalSet::new()
            .run_until(async {
                let calls = Arc::new(std::sync::Mutex::new(Vec::new()));
                let client = Client::new(
                    tsclient_rs::generateIdentity(0),
                    "127.0.0.1:9987".into(),
                    "Self".into(),
                    tsclient_rs::ClientOptions {
                        command_middleware: vec![Box::new(SelectiveErrorMiddleware {
                            calls: Arc::clone(&calls),
                            deny_prefixes: vec!["channelsubscribeall"],
                        })],
                        ..Default::default()
                    },
                );
                client.mark_connected();
                let mut actor = audio_actor();
                actor.client = Some(Arc::new(client));
                let mut events = actor.events.subscribe();

                actor.subscribe_all_channels().await;
                assert!(!actor.directory.subscribed_all_channels());
                assert!(
                    calls
                        .lock()
                        .unwrap()
                        .iter()
                        .any(|c| c.starts_with("channelsubscribeall"))
                );
                let logs: Vec<String> = std::iter::from_fn(|| events.try_recv().ok())
                    .filter_map(|ev| match ev {
                        SessionEvent::Log { level, message } if level == "warn" => Some(message),
                        _ => None,
                    })
                    .collect();
                assert!(
                    logs.iter()
                        .any(|msg| msg.contains("on-demand channel subscriptions"))
                );
            })
            .await;
    }

    #[tokio::test]
    async fn realtime_channel_events_cover_all_six_notifications_cascade_delete_and_disable_polling()
     {
        tokio::task::LocalSet::new()
            .run_until(async {
                let calls = Arc::new(std::sync::Mutex::new(Vec::new()));
                let client = Client::new(
                    tsclient_rs::generateIdentity(0),
                    "127.0.0.1:9987".into(),
                    "Self".into(),
                    tsclient_rs::ClientOptions {
                        command_middleware: vec![Box::new(SelectiveErrorMiddleware {
                            calls: Arc::clone(&calls),
                            deny_prefixes: vec![],
                        })],
                        ..Default::default()
                    },
                );
                client.mark_connected();

                let mut actor = audio_actor();
                actor.client = Some(Arc::new(client));
                actor.connection_epoch = 4;
                actor.self_client_id = Some(1);
                actor.self_channel_id = 10;
                actor.state = SessionState::Connected {
                    client_id: 1,
                    channel_id: 10,
                };
                actor.set_fallback_sync_interval(None);

                // Fallback polling disabled: snapshot tick issues zero commands.
                actor.handle_snapshot_tick().await;
                assert!(calls.lock().unwrap().is_empty());

                let initial_channels = vec![
                    ChannelView {
                        icon_id: Some(77),
                        id: 10,
                        parent_id: 0,
                        order: Some(0),
                        name: "Lobby".into(),
                        description: "Welcome".into(),
                        max_clients: Some(10),
                        max_clients_limited: Some(true),
                        password_protected: Some(true),
                    },
                    ChannelView {
                        icon_id: None,
                        id: 20,
                        parent_id: 0,
                        order: Some(10),
                        name: "Squad".into(),
                        description: String::new(),
                        max_clients: None,
                        max_clients_limited: Some(false),
                        password_protected: Some(false),
                    },
                    ChannelView {
                        icon_id: None,
                        id: 21,
                        parent_id: 20,
                        order: Some(0),
                        name: "Squad-A".into(),
                        description: String::new(),
                        max_clients: None,
                        max_clients_limited: Some(false),
                        password_protected: Some(false),
                    },
                    ChannelView {
                        icon_id: None,
                        id: 22,
                        parent_id: 21,
                        order: Some(0),
                        name: "Squad-A-1".into(),
                        description: String::new(),
                        max_clients: None,
                        max_clients_limited: Some(false),
                        password_protected: Some(false),
                    },
                ];
                actor.commit_snapshot(
                    initial_channels,
                    vec![ClientView::from(client_info(1, 10, "Self"))],
                    true,
                );
                actor.directory.record_subscribed_channel(20);
                actor.directory.record_subscribed_channel(21);
                actor.directory.mark_subscribe_denied(22);
                let mut events = actor.events.subscribe();

                // 1. ChannelCreated inserts right after Lobby (id=10) and emits Channels (not Snapshot).
                actor
                    .handle_signal(SessionSignal::ChannelCreated {
                        epoch: 4,
                        event: Box::new(tsclient_rs::ChannelCreatedEvent {
                            channel_id: 15,
                            parent_id: 0,
                            channel: ChannelInfo {
                                id: 15,
                                parent_id: 0,
                                order: 10,
                                name: "Mid".into(),
                                password_protected: Some(false),
                                ..ChannelInfo::default()
                            },
                            changes: tsclient_rs::ChannelChanges::default(),
                            invoker_id: 2,
                            invoker_name: "Admin".into(),
                            invoker_uid: "admin".into(),
                        }),
                    })
                    .await;
                let Some(SessionEvent::Channels { channels }) = events.try_recv().ok() else {
                    panic!("expected SessionEvent::Channels on ChannelCreated");
                };
                let ids: Vec<u64> = channels.iter().map(|c| c.id).collect();
                assert_eq!(ids, vec![10, 15, 20, 21, 22]);

                // 2. ChannelEdited clears icon_id / max_clients / password and updates self codec quality.
                actor
                    .handle_signal(SessionSignal::ChannelEdited {
                        epoch: 4,
                        event: Box::new(tsclient_rs::ChannelEditedEvent {
                            channel_id: 10,
                            reason_id: 10,
                            changes: tsclient_rs::ChannelChanges {
                                name: Some("Main Hall".into()),
                                icon_id: tsclient_rs::Patch::Clear,
                                max_clients: tsclient_rs::Patch::Set(-1),
                                is_max_clients_unlimited: tsclient_rs::Patch::Set(true),
                                password_protected: tsclient_rs::Patch::Clear,
                                codec_quality: tsclient_rs::Patch::Set(9),
                                ..Default::default()
                            },
                            invoker_id: 2,
                            invoker_name: "Admin".into(),
                            invoker_uid: "admin".into(),
                            current: None,
                        }),
                    })
                    .await;
                assert_eq!(actor.current_codec_quality, Some(9));
                let Some(SessionEvent::Channels { channels }) = events.try_recv().ok() else {
                    panic!("expected SessionEvent::Channels on ChannelEdited");
                };
                let lobby = channels.iter().find(|c| c.id == 10).unwrap();
                assert_eq!(lobby.name, "Main Hall");
                assert_eq!(lobby.icon_id, None);
                assert_eq!(lobby.max_clients, None);
                assert_eq!(lobby.max_clients_limited, Some(false));
                assert_eq!(lobby.password_protected, Some(false));

                // Duplicate no-op edit short-circuits without emitting.
                actor
                    .handle_signal(SessionSignal::ChannelEdited {
                        epoch: 4,
                        event: Box::new(tsclient_rs::ChannelEditedEvent {
                            channel_id: 10,
                            reason_id: 10,
                            changes: tsclient_rs::ChannelChanges {
                                name: Some("Main Hall".into()),
                                ..Default::default()
                            },
                            invoker_id: 2,
                            invoker_name: "Admin".into(),
                            invoker_uid: "admin".into(),
                            current: None,
                        }),
                    })
                    .await;
                assert!(events.try_recv().is_err());

                // 3. ChannelMoved moves channel 15 to first root position (order=0).
                actor
                    .handle_signal(SessionSignal::ChannelMoved {
                        epoch: 4,
                        event: tsclient_rs::ChannelMovedEvent {
                            channel_id: 15,
                            parent_id: 0,
                            order: 0,
                            reason_id: 0,
                            invoker_id: 2,
                            invoker_name: "Admin".into(),
                            invoker_uid: "admin".into(),
                        },
                    })
                    .await;
                let Some(SessionEvent::Channels { channels }) = events.try_recv().ok() else {
                    panic!("expected SessionEvent::Channels on ChannelMoved");
                };
                let ids: Vec<u64> = channels.iter().map(|c| c.id).collect();
                assert_eq!(ids, vec![15, 10, 20, 21, 22]);

                // 4. ChannelDescriptionChanged emits targeted invalidation.
                actor
                    .handle_signal(SessionSignal::ChannelDescriptionChanged {
                        epoch: 4,
                        channel_id: 10,
                    })
                    .await;
                assert!(matches!(
                    events.try_recv(),
                    Ok(SessionEvent::ChannelDescriptionsInvalidated { channel_ids })
                        if channel_ids == vec![10]
                ));

                // 5. ChannelPasswordChanged queries channelinfo and updates password_protected.
                actor.directory.set_test_channel_info(
                    15,
                    ChannelInfoLookup {
                        codec: Some(4),
                        codec_quality: Some(6),
                        channel: Some(ChannelView {
                            icon_id: None,
                            id: 15,
                            parent_id: 0,
                            order: Some(0),
                            name: "Mid".into(),
                            description: String::new(),
                            max_clients: None,
                            max_clients_limited: Some(false),
                            password_protected: Some(true),
                        }),
                    },
                );
                actor
                    .handle_signal(SessionSignal::ChannelPasswordChanged {
                        epoch: 4,
                        channel_id: 15,
                    })
                    .await;
                let Some(SessionEvent::Channels { channels }) = events.try_recv().ok() else {
                    panic!("expected SessionEvent::Channels on ChannelPasswordChanged");
                };
                assert_eq!(
                    channels
                        .iter()
                        .find(|c| c.id == 15)
                        .unwrap()
                        .password_protected,
                    Some(true)
                );

                // 6. ChannelDeleted on parent 20 cascades to subtree [20, 21, 22]:
                // removes subscriptions, denied set, snapshot rows, and invalidates all descriptions.
                actor
                    .handle_signal(SessionSignal::ChannelDeleted {
                        epoch: 4,
                        event: Box::new(tsclient_rs::ChannelDeletedEvent {
                            channel_id: 20,
                            previous: None,
                            invoker_id: 2,
                            invoker_name: "Admin".into(),
                            invoker_uid: "admin".into(),
                        }),
                    })
                    .await;
                assert!(actor.directory.subscribed_channels().is_empty());
                assert!(!actor.directory.is_subscribe_denied(22));
                let emitted: Vec<SessionEvent> =
                    std::iter::from_fn(|| events.try_recv().ok()).collect();
                assert!(emitted.iter().any(|ev| matches!(
                    ev,
                    SessionEvent::ChannelDescriptionsInvalidated { channel_ids }
                        if channel_ids == &vec![20, 21, 22]
                )));
                let remaining = emitted
                    .iter()
                    .find_map(|ev| match ev {
                        SessionEvent::Channels { channels } => Some(channels),
                        _ => None,
                    })
                    .expect("expected Channels event after subtree delete");
                let remaining_ids: Vec<u64> = remaining.iter().map(|c| c.id).collect();
                assert_eq!(remaining_ids, vec![15, 10]);
            })
            .await;
    }
}
