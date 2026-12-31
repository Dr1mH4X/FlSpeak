//! 频道与成员目录状态机、快照提交与频道信息查询。

mod sync;
#[cfg(test)]
mod tests;

use std::collections::{HashSet, VecDeque};

use super::snapshot::*;
use super::*;

pub(super) type SnapshotPair = (Vec<ChannelView>, Vec<ClientView>);
pub(super) type SharedSnapshotPair = (Arc<Vec<ChannelView>>, Vec<Arc<ClientView>>);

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
    last_snapshot: Option<SharedSnapshotPair>,
    known_clients: HashMap<i32, Arc<ClientView>>,
    channel_list_allowed: Option<bool>,
    client_list_allowed: Option<bool>,
    subscribed_all_channels: bool,
    subscribed_channels: VecDeque<u64>,
    denied_subscribe_channels: HashSet<u64>,
    last_view_revision: u64,
    view_live_logged: bool,
    self_server_groups: Vec<u64>,
    self_channel_group_id: Option<u64>,
    /// `notifyservergroupclientadded`/`deleted` 权威覆盖（绑定非空 `uid` 防止 `clid` 复用污染）。
    server_group_overrides: HashMap<i32, (Option<String>, Vec<u64>)>,
    /// 跨频道移动后已清空频道组的 `(client_id -> new_channel_id)`（`ViewStore` 保留旧频道组）。
    moved_channel_group_cleared: HashMap<i32, u64>,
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
        self.self_channel_group_id = None;
        self.server_group_overrides.clear();
        self.server_group_overrides.shrink_to_fit();
        self.moved_channel_group_cleared.clear();
        self.moved_channel_group_cleared.shrink_to_fit();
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
        if self.server_group_overrides.is_empty() {
            self.server_group_overrides.shrink_to_fit();
        }
        if self.moved_channel_group_cleared.is_empty() {
            self.moved_channel_group_cleared.shrink_to_fit();
        }
    }

    pub(super) fn reset_on_channel_change(&mut self) {
        self.reset_permissions();
    }

    pub(super) fn reset_permissions(&mut self) {
        self.channel_list_allowed = None;
        self.client_list_allowed = None;
        self.denied_subscribe_channels.clear();
        self.channel_tools.reset_permissions();
    }

    pub(super) fn apply_own_permission_notification(
        &mut self,
        params: &HashMap<String, String>,
    ) -> bool {
        self.channel_tools.apply_own_permission_notification(params)
    }

    pub(super) fn reset_group_definitions(&mut self) {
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

    pub(super) fn self_server_groups_owned(&self) -> Vec<u64> {
        self.self_server_groups.clone()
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

    pub(super) fn set_self_channel_group(&mut self, channel_group_id: Option<u64>) {
        self.self_channel_group_id = channel_group_id.filter(|&id| id != 0);
    }

    pub(super) fn sync_self_channel_group(&mut self, channel_group_id: Option<u64>) -> bool {
        let normalized = channel_group_id.filter(|&id| id != 0);
        if self.self_channel_group_id != normalized {
            self.self_channel_group_id = normalized;
            self.reset_permissions();
            true
        } else {
            false
        }
    }

    pub(super) fn apply_client_server_group_change(
        &mut self,
        client_id: i32,
        uid: Option<&str>,
        group_id: u64,
        added: bool,
        fallback_groups: Option<&[u64]>,
    ) -> Option<ClientView> {
        if group_id == 0 {
            return None;
        }
        let existing = self.known_client_row(client_id);
        let bound_uid = uid
            .filter(|value| !value.is_empty())
            .map(str::to_string)
            .or_else(|| {
                existing
                    .as_ref()
                    .filter(|row| !row.uid.is_empty())
                    .map(|row| row.uid.clone())
            });
        let matching_override = self
            .server_group_overrides
            .get(&client_id)
            .filter(|(saved_uid, _)| match (saved_uid, &bound_uid) {
                (Some(saved), Some(current)) => saved == current,
                _ => true,
            })
            .map(|(_, groups)| groups.clone());
        let mut groups = existing
            .as_ref()
            .map(|row| row.server_groups.clone())
            .or(matching_override)
            .or_else(|| fallback_groups.map(<[u64]>::to_vec))
            .unwrap_or_default();
        if added {
            groups.push(group_id);
        } else {
            groups.retain(|&id| id != group_id);
        }
        let normalized = Self::normalize_server_groups(&groups);
        self.server_group_overrides
            .insert(client_id, (bound_uid, normalized.clone()));
        let mut row = existing?;
        row.server_groups = normalized;
        self.update_existing_client(row.clone());
        Some(row)
    }

    pub(super) fn apply_client_channel_group_change(
        &mut self,
        client_id: i32,
        channel_id: u64,
        channel_group_id: u64,
        inherited_channel_id: u64,
    ) -> Option<ClientView> {
        if self.moved_channel_group_cleared.get(&client_id) == Some(&channel_id) {
            self.moved_channel_group_cleared.remove(&client_id);
        }
        let mut row = self.known_client_row(client_id)?;
        if channel_id != 0 && row.channel_id != 0 && row.channel_id != channel_id {
            return None;
        }
        let effective_channel_id = if channel_id != 0 {
            channel_id
        } else {
            row.channel_id
        };
        row.channel_group_id = (channel_group_id != 0).then_some(channel_group_id);
        row.channel_group_inherited_channel_id = (channel_group_id != 0
            && inherited_channel_id != 0
            && inherited_channel_id != effective_channel_id)
            .then_some(inherited_channel_id);
        self.update_existing_client(row.clone());
        Some(row)
    }

    pub(super) fn note_client_moved_channel_cleared(&mut self, client_id: i32, channel_id: u64) {
        self.moved_channel_group_cleared
            .insert(client_id, channel_id);
    }

    pub(super) fn clear_client_group_overrides(&mut self, client_id: i32) {
        self.server_group_overrides.remove(&client_id);
        self.moved_channel_group_cleared.remove(&client_id);
    }

    pub(super) fn clear_server_group_override(&mut self, client_id: i32) {
        self.server_group_overrides.remove(&client_id);
    }

    pub(super) fn clear_moved_channel_group(&mut self, client_id: i32) {
        self.moved_channel_group_cleared.remove(&client_id);
    }

    pub(super) fn clear_server_group_overrides(
        &mut self,
        client_ids: impl IntoIterator<Item = i32>,
    ) {
        for client_id in client_ids {
            self.server_group_overrides.remove(&client_id);
        }
    }

    pub(super) fn clear_moved_channel_groups(&mut self, client_ids: impl IntoIterator<Item = i32>) {
        for client_id in client_ids {
            self.moved_channel_group_cleared.remove(&client_id);
        }
    }

    pub(super) fn server_group_override(&self, client_id: i32, uid: &str) -> Option<&[u64]> {
        let (bound_uid, groups) = self.server_group_overrides.get(&client_id)?;
        if let Some(expected) = bound_uid
            && !uid.is_empty()
            && expected != uid
        {
            return None;
        }
        Some(groups.as_slice())
    }

    pub(super) fn is_channel_group_cleared(&self, client_id: i32, channel_id: u64) -> bool {
        self.moved_channel_group_cleared.get(&client_id) == Some(&channel_id)
    }

    pub(super) fn overlay_view_store_overrides(&mut self, clients: &mut [ClientView]) {
        for client in clients {
            if let Some((bound_uid, groups)) = self.server_group_overrides.get(&client.id) {
                let uid_matches = match bound_uid {
                    Some(expected) if !client.uid.is_empty() => expected == &client.uid,
                    _ => true,
                };
                if uid_matches {
                    client.server_groups = groups.clone();
                } else {
                    self.server_group_overrides.remove(&client.id);
                }
            }
            if self.moved_channel_group_cleared.get(&client.id) == Some(&client.channel_id) {
                client.channel_group_id = None;
                client.channel_group_inherited_channel_id = None;
            }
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

    pub(super) fn snapshot_slices(&self) -> (&[ChannelView], &[Arc<ClientView>]) {
        self.last_snapshot
            .as_ref()
            .map(|(channels, clients)| (channels.as_slice(), clients.as_slice()))
            .unwrap_or((&[], &[]))
    }

    pub(super) fn snapshot_channels_arc(&self) -> Option<Arc<Vec<ChannelView>>> {
        self.last_snapshot
            .as_ref()
            .map(|(channels, _)| Arc::clone(channels))
    }

    pub(super) fn snapshot_client_arc(&self, id: i32) -> Option<Arc<ClientView>> {
        self.last_snapshot
            .as_ref()
            .and_then(|(_, clients)| clients.iter().find(|client| client.id == id).cloned())
    }

    pub(super) fn snapshot_arcs(&self) -> Option<SharedSnapshotPair> {
        self.last_snapshot
            .as_ref()
            .map(|(channels, clients)| (Arc::clone(channels), clients.clone()))
    }

    pub(super) fn snapshot_clone(&self) -> Option<SnapshotPair> {
        self.last_snapshot.as_ref().map(|(channels, clients)| {
            (
                channels.as_ref().clone(),
                clients.iter().map(|c| c.as_ref().clone()).collect(),
            )
        })
    }

    pub(super) fn known_client_row(&self, id: i32) -> Option<ClientView> {
        self.known_clients
            .get(&id)
            .map(|client| client.as_ref().clone())
            .or_else(|| {
                self.last_snapshot.as_ref().and_then(|(_, clients)| {
                    clients
                        .iter()
                        .find(|client| client.id == id)
                        .map(|client| client.as_ref().clone())
                })
            })
    }

    pub(super) fn upsert_client(&mut self, client: ClientView) {
        let shared = Arc::new(client);
        self.known_clients.insert(shared.id, Arc::clone(&shared));
        if let Some((_, clients)) = &mut self.last_snapshot {
            upsert_sorted_client_arc(clients, shared);
        }
    }

    pub(super) fn update_existing_client(&mut self, client: ClientView) {
        let shared = Arc::new(client);
        self.known_clients.insert(shared.id, Arc::clone(&shared));
        if let Some((_, clients)) = &mut self.last_snapshot {
            update_existing_sorted_client_arc(clients, shared);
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
        let existing = self.known_clients.get(&id).cloned().or_else(|| {
            self.last_snapshot
                .as_ref()
                .and_then(|(_, clients)| clients.iter().find(|client| client.id == id).cloned())
        });
        if let Some(existing) = existing {
            let mut updated = existing.as_ref().clone();
            apply(&mut updated);
            let shared = Arc::new(updated);
            if self.known_clients.contains_key(&id) {
                self.known_clients.insert(id, Arc::clone(&shared));
            }
            if let Some((_, clients)) = &mut self.last_snapshot
                && let Some(slot) = clients.iter_mut().find(|client| client.id == id)
            {
                *slot = shared;
            }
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

    fn clients_equal(existing: &[Arc<ClientView>], incoming: &[ClientView]) -> bool {
        existing.len() == incoming.len()
            && existing
                .iter()
                .zip(incoming.iter())
                .all(|(old, new)| old.as_ref() == new)
    }

    fn build_client_arcs(&self, incoming: &[ClientView]) -> Vec<Arc<ClientView>> {
        incoming
            .iter()
            .map(|client| {
                if let Some(existing) = self.known_clients.get(&client.id)
                    && existing.as_ref() == client
                {
                    return Arc::clone(existing);
                }
                Arc::new(client.clone())
            })
            .collect()
    }

    fn sync_clients_cache(
        &mut self,
        clients: &[Arc<ClientView>],
        self_client_id: Option<i32>,
    ) -> Option<String> {
        self.known_clients = clients
            .iter()
            .map(|client| (client.id, Arc::clone(client)))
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
        let next_clients = self.build_client_arcs(&clients);
        let self_uid = self.sync_clients_cache(&next_clients, self_client_id);
        let emitted = match self.last_snapshot.as_ref() {
            None => {
                self.last_snapshot = Some((Arc::new(channels.clone()), next_clients));
                Some(SnapshotDiff::Full(channels, clients))
            }
            Some((old_channels, old_clients)) => {
                let clients_unchanged = Self::clients_equal(old_clients, &clients);
                if force || !clients_unchanged {
                    let next_channels = if old_channels.as_ref() == &channels {
                        Arc::clone(old_channels)
                    } else {
                        Arc::new(channels.clone())
                    };
                    let stored_clients = if clients_unchanged {
                        old_clients.clone()
                    } else {
                        next_clients
                    };
                    self.last_snapshot = Some((next_channels, stored_clients));
                    Some(SnapshotDiff::Full(channels, clients))
                } else if old_channels.as_ref() != &channels {
                    let kept_clients = old_clients.clone();
                    self.last_snapshot = Some((Arc::new(channels.clone()), kept_clients));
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
        if old_channels.as_ref() == &channels {
            return None;
        }
        *old_channels = Arc::new(channels.clone());
        Some(channels)
    }

    pub(super) fn collect_subtree_ids(&self, root_id: u64) -> Vec<u64> {
        let Some((channels, _)) = self.last_snapshot.as_ref() else {
            return vec![root_id];
        };
        let mut children_by_parent: HashMap<u64, Vec<u64>> = HashMap::new();
        for channel in channels.iter() {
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
            let mut channels = existing.as_ref().clone();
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
        if Self::clients_equal(old_clients, &clients) {
            return SnapshotCommit {
                emitted: None,
                self_uid: None,
            };
        }
        let channels_arc = Arc::clone(channels);
        let channels = channels_arc.as_ref().clone();
        let next_clients = self.build_client_arcs(&clients);
        let self_uid = self.sync_clients_cache(&next_clients, self_client_id);
        self.last_snapshot = Some((channels_arc, next_clients));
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
        self.last_snapshot = Some((
            Arc::new(channels),
            clients.into_iter().map(Arc::new).collect(),
        ));
    }

    #[cfg(test)]
    pub(super) fn insert_known_client_for_test(&mut self, client: ClientView) {
        self.known_clients.insert(client.id, Arc::new(client));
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
    let info = tsclient_rs::get_channel_info(client, channel_id, None)
        .await
        .map_err(protocol_error)?;
    let codec = Some(info.codec);
    let codec_quality = Some(info.codec_quality);
    let channel = (!info.name.is_empty()).then(|| channel_view(info));
    Ok(ChannelInfoLookup {
        codec,
        codec_quality,
        channel,
    })
}
