//! 频道与成员目录状态机、快照提交与频道信息查询。

mod sync;
#[cfg(test)]
mod tests;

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
