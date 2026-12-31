use std::collections::HashSet;

use super::*;

pub(super) fn order_channel_views(channels: Vec<ChannelInfo>) -> Vec<ChannelView> {
    let views: Vec<ChannelView> = channels.into_iter().map(channel_view).collect();
    order_channels(views)
}

/// 按 TeamSpeak `channel_order` 前驱链表语义排序同级频道。
///
/// 链不完整（前驱缺失、重复、缺失值或成环）的频道按输入顺序兜底追加。
pub(super) fn order_siblings(siblings: Vec<ChannelView>) -> Vec<ChannelView> {
    if siblings.len() < 2 || siblings.iter().all(|c| c.order.is_none()) {
        return siblings;
    }
    let ids: HashSet<u64> = siblings.iter().map(|c| c.id).collect();
    let mut after: HashMap<u64, Vec<usize>> = HashMap::new();
    let mut unlinked = Vec::new();
    for (idx, channel) in siblings.iter().enumerate() {
        match channel.order {
            Some(predecessor) => {
                let key = if predecessor == 0 || !ids.contains(&predecessor) {
                    0
                } else {
                    predecessor
                };
                after.entry(key).or_default().push(idx);
            }
            None => unlinked.push(idx),
        }
    }

    let mut slots: Vec<Option<ChannelView>> = siblings.into_iter().map(Some).collect();
    let mut visited = HashSet::with_capacity(slots.len());
    let mut ordered = Vec::with_capacity(slots.len());

    let push_chain = |start_indices: &[usize],
                      slots: &mut [Option<ChannelView>],
                      after: &HashMap<u64, Vec<usize>>,
                      visited: &mut HashSet<u64>,
                      ordered: &mut Vec<ChannelView>| {
        let mut stack: Vec<usize> = start_indices.iter().copied().rev().collect();
        while let Some(idx) = stack.pop() {
            let Some(channel) = slots[idx].take() else {
                continue;
            };
            if !visited.insert(channel.id) {
                continue;
            }
            let id = channel.id;
            ordered.push(channel);
            if let Some(followers) = after.get(&id) {
                for &next_idx in followers.iter().rev() {
                    stack.push(next_idx);
                }
            }
        }
    };

    if let Some(roots) = after.get(&0) {
        push_chain(roots, &mut slots, &after, &mut visited, &mut ordered);
    }
    push_chain(&unlinked, &mut slots, &after, &mut visited, &mut ordered);
    for idx in 0..slots.len() {
        if slots[idx].is_some() {
            push_chain(&[idx], &mut slots, &after, &mut visited, &mut ordered);
        }
    }
    ordered
}

/// 按树层级与同级 `channel_order` 前驱链表将频道整理为前序展示顺序。
pub(super) fn order_channels(channels: Vec<ChannelView>) -> Vec<ChannelView> {
    if channels.len() < 2 {
        return channels;
    }
    let channel_ids: HashSet<u64> = channels.iter().map(|c| c.id).collect();
    let mut roots = Vec::new();
    let mut children_by_parent: HashMap<u64, Vec<ChannelView>> = HashMap::new();
    for channel in channels {
        if channel_ids.contains(&channel.parent_id) {
            children_by_parent
                .entry(channel.parent_id)
                .or_default()
                .push(channel);
        } else {
            roots.push(channel);
        }
    }
    let ordered_roots = order_siblings(roots);
    for siblings in children_by_parent.values_mut() {
        let taken = std::mem::take(siblings);
        *siblings = order_siblings(taken);
    }

    let mut ordered = Vec::with_capacity(channel_ids.len());
    let mut visited = HashSet::with_capacity(channel_ids.len());
    let mut stack: Vec<ChannelView> = ordered_roots.into_iter().rev().collect();
    while let Some(channel) = stack.pop() {
        if !visited.insert(channel.id) {
            continue;
        }
        let id = channel.id;
        ordered.push(channel);
        if let Some(children) = children_by_parent.remove(&id) {
            for child in children.into_iter().rev() {
                stack.push(child);
            }
        }
    }
    // 兜底保留父子成环的孤立子图，避免频道丢失。
    let mut remaining: Vec<ChannelView> = children_by_parent.into_values().flatten().collect();
    remaining.sort_by_key(|c| c.id);
    for channel in remaining {
        if visited.insert(channel.id) {
            ordered.push(channel);
        }
    }
    ordered
}

pub(super) fn merge_channels(
    incoming_channels: Vec<ChannelView>,
    previous_channels: &[ChannelView],
) -> Vec<ChannelView> {
    let prev_by_id: HashMap<u64, &ChannelView> = previous_channels
        .iter()
        .map(|channel| (channel.id, channel))
        .collect();
    let mut merged_channels = Vec::with_capacity(incoming_channels.len());

    for mut channel in incoming_channels {
        if let Some(prev) = prev_by_id.get(&channel.id) {
            channel.order = channel.order.or(prev.order);
            // `icon_id: None` 表示已清空或无图标，严禁用旧值覆盖复活；
            // `max_clients` 仅在整组人数上限字段全部缺失时回退旧值，避免把刚改为“无上限(-1)”的频道复活。
            if channel.max_clients.is_none() && channel.max_clients_limited.is_none() {
                channel.max_clients = prev.max_clients;
                channel.max_clients_limited = prev.max_clients_limited;
            }
            channel.password_protected = channel.password_protected.or(prev.password_protected);
        }
        merged_channels.push(channel);
    }

    order_channels(merged_channels)
}

/// 将 `tsclient-rs` 的三态 `ChannelChanges`（未变 / 显式清空 / 设新值）合入 `ChannelView`，
/// 防止清空图标、人数上限、密码标记或话题摘要时旧值复活。
pub(super) fn apply_channel_changes_to_view(
    row: &mut ChannelView,
    changes: &tsclient_rs::ChannelChanges,
) {
    use tsclient_rs::Patch;

    if let Some(parent_id) = changes.parent_id {
        row.parent_id = parent_id;
    }
    if let Some(order) = changes.order {
        row.order = Some(order);
    }
    if let Some(ref name) = changes.name {
        row.name = name.clone();
    }
    match changes.icon_id {
        Patch::Set(icon_id) => row.icon_id = Some(icon_id),
        Patch::Clear => row.icon_id = None,
        Patch::Unchanged => {}
    }
    if let Some(protected) = changes.has_password {
        row.password_protected = Some(protected);
    }
    if let Some(limit) = changes.max_clients {
        row.max_clients = u16::try_from(limit).ok();
    }
    match changes.is_max_clients_unlimited {
        Patch::Set(unlimited) => {
            row.max_clients_limited = Some(!unlimited);
            if unlimited {
                row.max_clients = None;
            }
        }
        Patch::Clear => row.max_clients_limited = None,
        Patch::Unchanged => {}
    }
    match (&changes.description, changes.topic.as_deref()) {
        (Patch::Set(desc), _) if !desc.is_empty() => {
            row.description = crate::text_format::bbcode_to_markdown(desc);
        }
        (_, Some(topic)) if !topic.is_empty() => {
            row.description = crate::text_format::bbcode_to_markdown(topic);
        }
        (Patch::Clear | Patch::Set(_), _) | (Patch::Unchanged, Some("")) => {
            row.description.clear();
        }
        (Patch::Unchanged, None) => {}
        (Patch::Unchanged, Some(_)) => unreachable!(),
    }
}

/// 统一频道成员排序：`talk_power` 降序 → `nickname` 不区分大小写升序 → `id` 升序。
pub(super) fn cmp_clients(a: &ClientView, b: &ClientView) -> std::cmp::Ordering {
    b.talk_power
        .cmp(&a.talk_power)
        .then_with(|| a.nickname.to_lowercase().cmp(&b.nickname.to_lowercase()))
        .then_with(|| a.id.cmp(&b.id))
}

pub(super) fn sort_clients(clients: &mut [ClientView]) {
    clients.sort_by(cmp_clients);
}

pub(super) fn sort_client_arcs(clients: &mut [Arc<ClientView>]) {
    clients.sort_by(|a, b| cmp_clients(a.as_ref(), b.as_ref()));
}

pub(super) fn upsert_sorted_client_arc(
    clients: &mut Vec<Arc<ClientView>>,
    client: Arc<ClientView>,
) {
    match clients.iter_mut().find(|existing| existing.id == client.id) {
        Some(existing) => *existing = client,
        None => clients.push(client),
    }
    sort_client_arcs(clients);
}

pub(super) fn update_existing_sorted_client_arc(
    clients: &mut [Arc<ClientView>],
    client: Arc<ClientView>,
) -> bool {
    if let Some(existing) = clients.iter_mut().find(|existing| existing.id == client.id) {
        *existing = client;
        sort_client_arcs(clients);
        true
    } else {
        false
    }
}

pub(super) fn is_server_query_type(client_type: i32) -> bool {
    tsclient_rs::ClientType::from_code(client_type) == Some(tsclient_rs::ClientType::Query)
}

pub(super) fn apply_changes_to_client_view(
    row: &mut ClientView,
    changes: &tsclient_rs::ClientChanges,
) {
    use tsclient_rs::Patch;

    if let Some(ref nickname) = changes.nickname {
        row.nickname = nickname.clone();
    }
    if let Some(client_type) = changes.r#type {
        row.is_server_query = is_server_query_type(client_type);
    }
    match &changes.uid {
        Patch::Set(uid) => row.uid = uid.clone(),
        Patch::Clear => row.uid.clear(),
        Patch::Unchanged => {}
    }
    match changes.talk_power {
        Patch::Set(power) => row.talk_power = power,
        Patch::Clear => row.talk_power = 0,
        Patch::Unchanged => {}
    }
    changes.input_muted.apply_to(&mut row.input_muted);
    changes.output_muted.apply_to(&mut row.output_muted);
    changes
        .output_only_muted
        .apply_to(&mut row.output_only_muted);
    changes.input_hardware.apply_to(&mut row.has_input_hardware);
    changes
        .output_hardware
        .apply_to(&mut row.has_output_hardware);
    changes.away.apply_to(&mut row.away);
    changes.away_message.apply_to(&mut row.away_message);
    changes
        .is_priority_speaker
        .apply_to(&mut row.is_priority_speaker);
    changes.is_recording.apply_to(&mut row.is_recording);
    changes.icon_id.apply_to(&mut row.icon_id);
    let prev_cgid = row.channel_group_id;
    changes.channel_group_id.apply_to(&mut row.channel_group_id);
    if row.channel_group_id == Some(0) {
        row.channel_group_id = None;
    }
    if changes.channel_group_inherited_channel_id.is_unchanged()
        && !changes.channel_group_id.is_unchanged()
        && row.channel_group_id != prev_cgid
    {
        row.channel_group_inherited_channel_id = None;
    } else {
        changes
            .channel_group_inherited_channel_id
            .apply_to(&mut row.channel_group_inherited_channel_id);
        if row.channel_group_inherited_channel_id == Some(0) {
            row.channel_group_inherited_channel_id = None;
        }
    }
    match &changes.server_groups {
        Patch::Set(groups) => row.server_groups = groups.clone(),
        Patch::Clear => row.server_groups.clear(),
        Patch::Unchanged => {}
    }
    changes.country.apply_to(&mut row.country);
    match changes.is_streaming {
        Patch::Set(streaming) => row.is_streaming = streaming,
        Patch::Clear => row.is_streaming = false,
        Patch::Unchanged => {}
    }
}

pub(super) fn merge_client_from_current(
    mut row: ClientView,
    prev: &ClientView,
    changes: &tsclient_rs::ClientChanges,
    is_self: bool,
) -> ClientView {
    if row.nickname.is_empty() && !prev.nickname.is_empty() {
        row.nickname = prev.nickname.clone();
    }
    if row.uid.is_empty() && !prev.uid.is_empty() {
        row.uid = prev.uid.clone();
    }
    let channel_changed = !is_self
        && row.channel_id != 0
        && prev.channel_id != 0
        && row.channel_id != prev.channel_id;
    if (row.channel_id == 0 || is_self) && prev.channel_id != 0 {
        row.channel_id = prev.channel_id;
    }
    if changes.talk_power.is_unchanged() && row.talk_power == 0 {
        row.talk_power = prev.talk_power;
    }
    if changes.input_muted.is_unchanged() {
        row.input_muted = row.input_muted.or(prev.input_muted);
    }
    if changes.output_muted.is_unchanged() {
        row.output_muted = row.output_muted.or(prev.output_muted);
    }
    if changes.output_only_muted.is_unchanged() {
        row.output_only_muted = row.output_only_muted.or(prev.output_only_muted);
    }
    if changes.input_hardware.is_unchanged() {
        row.has_input_hardware = row.has_input_hardware.or(prev.has_input_hardware);
    }
    if changes.output_hardware.is_unchanged() {
        row.has_output_hardware = row.has_output_hardware.or(prev.has_output_hardware);
    }
    if changes.away.is_unchanged() {
        row.away = row.away.or(prev.away);
    }
    if changes.away_message.is_unchanged() && row.away != Some(false) {
        row.away_message = row.away_message.or_else(|| prev.away_message.clone());
    }
    if changes.is_priority_speaker.is_unchanged() {
        row.is_priority_speaker = row.is_priority_speaker.or(prev.is_priority_speaker);
    }
    if changes.is_recording.is_unchanged() {
        row.is_recording = row.is_recording.or(prev.is_recording);
    }
    if changes.icon_id.is_unchanged() {
        row.icon_id = row.icon_id.or(prev.icon_id);
    }
    if !channel_changed {
        match (
            &changes.channel_group_id,
            &changes.channel_group_inherited_channel_id,
        ) {
            (tsclient_rs::Patch::Unchanged, tsclient_rs::Patch::Unchanged) => {
                if row.channel_group_id.is_none() {
                    row.channel_group_id = prev.channel_group_id;
                    row.channel_group_inherited_channel_id =
                        prev.channel_group_inherited_channel_id;
                }
            }
            (tsclient_rs::Patch::Clear, tsclient_rs::Patch::Unchanged) => {
                row.channel_group_id = None;
                row.channel_group_inherited_channel_id = None;
            }
            (tsclient_rs::Patch::Set(new_id), tsclient_rs::Patch::Unchanged) => {
                let normalized = (*new_id != 0).then_some(*new_id);
                row.channel_group_id = normalized;
                if normalized != prev.channel_group_id {
                    row.channel_group_inherited_channel_id = None;
                }
            }
            _ => {}
        }
    }
    if changes.server_groups.is_unchanged() && row.server_groups.is_empty() {
        row.server_groups = prev.server_groups.clone();
    }
    if changes.country.is_unchanged() {
        row.country = row.country.or_else(|| prev.country.clone());
    }
    if changes.is_streaming.is_unchanged() {
        row.is_streaming = row.is_streaming || prev.is_streaming;
    }
    if let Some(client_type) = changes.r#type {
        row.is_server_query = is_server_query_type(client_type);
    } else {
        row.is_server_query = row.is_server_query || prev.is_server_query;
    }
    row
}

pub(super) fn merge_clients(
    incoming_clients: Vec<ClientView>,
    previous_clients: &[ClientView],
    prune_departed: bool,
    self_channel_id: u64,
) -> Vec<ClientView> {
    let prev_by_id: HashMap<i32, &ClientView> = previous_clients
        .iter()
        .map(|client| (client.id, client))
        .collect();
    let mut merged = Vec::with_capacity(incoming_clients.len());
    let mut seen = HashSet::with_capacity(incoming_clients.len());

    for mut client in incoming_clients {
        seen.insert(client.id);
        if let Some(prev) = prev_by_id.get(&client.id) {
            let same_identity = (!client.uid.is_empty() && client.uid == prev.uid)
                || (client.uid.is_empty()
                    && prev.uid.is_empty()
                    && !client.nickname.is_empty()
                    && client.nickname == prev.nickname);
            if same_identity && !client.is_server_query && prev.is_server_query {
                client.is_server_query = true;
            }
            if client.nickname.is_empty() && !prev.nickname.is_empty() {
                client.nickname = prev.nickname.clone();
            }
            if client.uid.is_empty() && !prev.uid.is_empty() {
                client.uid = prev.uid.clone();
            }
            let channel_changed = client.channel_id != 0
                && prev.channel_id != 0
                && client.channel_id != prev.channel_id;
            if client.channel_id == 0 && prev.channel_id != 0 {
                client.channel_id = prev.channel_id;
            }
            client.input_muted = client.input_muted.or(prev.input_muted);
            client.output_muted = client.output_muted.or(prev.output_muted);
            client.output_only_muted = client.output_only_muted.or(prev.output_only_muted);
            client.has_input_hardware = client.has_input_hardware.or(prev.has_input_hardware);
            client.has_output_hardware = client.has_output_hardware.or(prev.has_output_hardware);
            client.away = client.away.or(prev.away);
            if client.away != Some(false) {
                client.away_message = client.away_message.or_else(|| prev.away_message.clone());
            }
            client.is_priority_speaker = client.is_priority_speaker.or(prev.is_priority_speaker);
            client.is_recording = client.is_recording.or(prev.is_recording);
            client.icon_id = client.icon_id.or(prev.icon_id);
            if same_identity && !channel_changed && client.channel_group_id.is_none() {
                client.channel_group_id = prev.channel_group_id;
                client.channel_group_inherited_channel_id = prev.channel_group_inherited_channel_id;
            }
            client.country = client.country.or_else(|| prev.country.clone());
        }
        merged.push(client);
    }

    if !prune_departed {
        for prev in previous_clients {
            if !seen.contains(&prev.id)
                && prev.channel_id != self_channel_id
                && prev.channel_id != 0
            {
                merged.push(prev.clone());
            }
        }
    }

    merged
}

/// 严格区分 `ChannelInfo::description` 与 `ChannelInfo::topic`：
/// 频道摘要优先使用独立描述，缺失或为空时仅在视图摘要层回退到频道主题。
pub(super) fn channel_summary_text<'a>(
    description: Option<&'a str>,
    topic: Option<&'a str>,
) -> &'a str {
    description
        .filter(|value| !value.is_empty())
        .or_else(|| topic.filter(|value| !value.is_empty()))
        .unwrap_or("")
}

pub(super) fn channel_view(channel: ChannelInfo) -> ChannelView {
    let topic = (!channel.topic.is_empty()).then_some(channel.topic.as_str());
    let summary = channel_summary_text(channel.description.as_deref(), topic);
    let max_clients = u16::try_from(channel.max_clients).ok();
    let max_clients_limited = channel.is_max_clients_unlimited.map(|unlimited| !unlimited);
    ChannelView {
        icon_id: channel.icon_id,
        id: channel.id,
        parent_id: channel.parent_id,
        order: Some(channel.order),
        name: channel.name,
        description: crate::text_format::bbcode_to_markdown(summary),
        max_clients,
        max_clients_limited,
        password_protected: Some(channel.has_password),
    }
}

/// clientlist 与 ViewStore 名册按 id 合并：clientlist 补全未订阅频道的在线成员，
/// ViewStore 补齐精确频道、`is_streaming` 与缺失字段；只在 ViewStore 里的成员原样保留。
pub(super) fn merged_clients(
    listed: Vec<ClientInfo>,
    directory: Vec<ClientInfo>,
) -> Vec<ClientView> {
    let mut directory_by_id: HashMap<i32, ClientInfo> =
        directory.into_iter().map(|info| (info.id, info)).collect();
    let mut rows: Vec<ClientView> = Vec::with_capacity(listed.len() + directory_by_id.len());
    for mut info in listed {
        if let Some(dir) = directory_by_id.remove(&info.id) {
            if info.nickname.is_empty() && !dir.nickname.is_empty() {
                info.nickname = dir.nickname;
            }
            let same_channel =
                info.channel_id == 0 || dir.channel_id == 0 || info.channel_id == dir.channel_id;
            if info.channel_id == 0 && dir.channel_id != 0 {
                info.channel_id = dir.channel_id;
            }
            info.uid = info.uid.filter(|uid| !uid.is_empty()).or(dir.uid);
            info.talk_power = info.talk_power.or(dir.talk_power);
            info.input_muted = info.input_muted.or(dir.input_muted);
            info.output_muted = info.output_muted.or(dir.output_muted);
            info.output_only_muted = info.output_only_muted.or(dir.output_only_muted);
            info.input_hardware = info.input_hardware.or(dir.input_hardware);
            info.output_hardware = info.output_hardware.or(dir.output_hardware);
            info.away = info.away.or(dir.away);
            if info.away != Some(false) {
                info.away_message = info.away_message.or(dir.away_message);
            }
            info.is_priority_speaker = info.is_priority_speaker.or(dir.is_priority_speaker);
            info.is_recording = info.is_recording.or(dir.is_recording);
            info.icon_id = info.icon_id.or(dir.icon_id);
            if same_channel {
                let info_cgid = info.channel_group_id.filter(|&id| id != 0);
                let dir_cgid = dir.channel_group_id.filter(|&id| id != 0);
                match info_cgid {
                    None => {
                        info.channel_group_id = dir_cgid;
                        info.channel_group_inherited_channel_id = dir_cgid.and_then(|_| {
                            dir.channel_group_inherited_channel_id
                                .filter(|&cid| cid != 0)
                        });
                    }
                    Some(cgid) => {
                        info.channel_group_id = Some(cgid);
                        if info.channel_group_inherited_channel_id.is_none()
                            && dir_cgid == Some(cgid)
                        {
                            info.channel_group_inherited_channel_id =
                                dir.channel_group_inherited_channel_id;
                        }
                    }
                }
            }
            info.server_groups = info.server_groups.or(dir.server_groups);
            info.country = info.country.or(dir.country);
            info.is_streaming = dir.is_streaming.or(info.is_streaming);
            if !is_server_query_type(info.r#type) && is_server_query_type(dir.r#type) {
                info.r#type = dir.r#type;
            }
        }
        rows.push(ClientView::from(info));
    }
    for (_, info) in directory_by_id {
        rows.push(ClientView::from(info));
    }
    rows
}

/// TeamSpeak 转义的常用子集；上游没导出 `unescape`，clientinfo 的原始行需要它。
pub(super) fn unescape_text(raw: &str) -> String {
    let mut out = String::with_capacity(raw.len());
    let mut chars = raw.chars();
    while let Some(c) = chars.next() {
        if c != '\\' {
            out.push(c);
            continue;
        }
        match chars.next() {
            Some('s') => out.push(' '),
            Some('p') => out.push('|'),
            Some('/') => out.push('/'),
            Some('\\') => out.push('\\'),
            Some(other) => {
                out.push('\\');
                out.push(other);
            }
            None => out.push('\\'),
        }
    }
    out
}

impl From<ClientInfo> for ClientView {
    fn from(info: ClientInfo) -> Self {
        Self {
            id: info.id,
            nickname: info.nickname,
            uid: info.uid.unwrap_or_default(),
            channel_id: info.channel_id,
            talk_power: info.talk_power.unwrap_or(0),
            input_muted: info.input_muted,
            output_muted: info.output_muted,
            output_only_muted: info.output_only_muted,
            has_input_hardware: info.input_hardware,
            has_output_hardware: info.output_hardware,
            away: info.away,
            away_message: info.away_message,
            is_priority_speaker: info.is_priority_speaker,
            is_recording: info.is_recording,
            icon_id: info.icon_id,
            channel_group_id: info.channel_group_id.filter(|&id| id != 0),
            channel_group_inherited_channel_id: info
                .channel_group_inherited_channel_id
                .filter(|&cid| cid != 0),
            server_groups: info.server_groups.unwrap_or_default(),
            country: info.country,
            is_streaming: info.is_streaming.unwrap_or(false),
            is_server_query: is_server_query_type(info.r#type),
            client_type: ClientType::Standard,
            app_name: None,
            app_version: None,
            capabilities: Vec::new(),
            bot_commands: Vec::new(),
            bot_commands_loaded: false,
            bot_command_prefix: None,
            web_panel: None,
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::actor::test_support::*;

    #[test]
    fn merged_clients_prefers_listed_flags_but_directory_channels() {
        let listed = vec![client_info(55, 0, "x414"), client_info(61, 0, "probe")];
        let directory = vec![client_info(55, 770, "x414")];
        let rows = merged_clients(listed, directory);
        assert_eq!(rows.len(), 2);
        let x414 = rows.iter().find(|row| row.id == 55).unwrap();
        assert_eq!(x414.channel_id, 770);
        // 目录里没有的自己这行也保留，等 clientinfo 补频道。
        assert_eq!(rows.iter().find(|row| row.id == 61).unwrap().channel_id, 0);
    }

    #[test]
    fn merged_clients_keeps_directory_only_members() {
        let directory = vec![client_info(55, 770, "x414")];
        let rows = merged_clients(Vec::new(), directory);
        assert_eq!(rows.len(), 1);
        assert_eq!(rows[0].channel_id, 770);
    }

    #[test]
    fn merged_clients_propagates_directory_is_streaming() {
        let listed = vec![client_info(55, 5, "Streamer")];
        let directory = vec![ClientInfo {
            is_streaming: Some(true),
            ..client_info(55, 5, "Streamer")
        }];
        let rows = merged_clients(listed, directory);
        assert_eq!(rows.len(), 1);
        assert!(rows[0].is_streaming);
    }

    #[test]
    fn unescape_text_handles_common_teamseek_escapes() {
        assert_eq!(unescape_text("Fl\\sSpeak"), "Fl Speak");
        // \| 不是转义序列（管道走 \p），按未知转义原样保留。
        assert_eq!(unescape_text("a\\/b\\|c\\\\d"), "a/b\\|c\\d");
        assert_eq!(unescape_text("ordinary\\sname"), "ordinary name");
        // 未知转义原样保留，尾部孤立反斜杠不吞字。
        assert_eq!(unescape_text("a\\qb"), "a\\qb");
        assert_eq!(unescape_text("tail\\"), "tail\\");
    }

    #[test]
    fn channel_view_distinguishes_topic_and_description_and_maps_limits() {
        let with_both = ChannelInfo {
            icon_id: Some(3763318035),
            id: 9,
            parent_id: 2,
            order: 12,
            name: "Lobby".to_string(),
            topic: "Public topic".to_string(),
            description: Some("Full description".to_string()),
            has_password: false,
            max_clients: 10,
            is_max_clients_unlimited: Some(false),
            codec: 5,
            ..ChannelInfo::default()
        };

        let view = channel_view(with_both);
        assert_eq!(view.icon_id, Some(3763318035));
        assert_eq!(view.order, Some(12));
        assert_eq!(view.description, "Full description");
        assert_eq!(view.max_clients, Some(10));
        assert_eq!(view.max_clients_limited, Some(true));
        assert_eq!(view.password_protected, Some(false));

        let topic_only = ChannelInfo {
            id: 10,
            parent_id: 0,
            order: 1,
            name: "TopicRoom".to_string(),
            topic: "Topic summary".to_string(),
            description: None,
            max_clients: -1,
            is_max_clients_unlimited: Some(true),
            ..ChannelInfo::default()
        };
        let fallback = channel_view(topic_only);
        assert_eq!(fallback.order, Some(1));
        assert_eq!(fallback.description, "Topic summary");
        assert_eq!(fallback.max_clients, None);
        assert_eq!(fallback.max_clients_limited, Some(false));
        assert_eq!(fallback.password_protected, Some(false));
    }

    fn channel_stub(id: u64, parent_id: u64, order: Option<u64>, name: &str) -> ChannelView {
        ChannelView {
            icon_id: None,
            id,
            parent_id,
            order,
            name: name.to_string(),
            description: String::new(),
            max_clients: None,
            max_clients_limited: None,
            password_protected: None,
        }
    }

    #[test]
    fn order_channels_follows_predecessor_links_and_handles_edge_cases() {
        // Predecessor chain: 10 (order=0) -> 30 (order=10) -> 20 (order=30),
        // with nested children: under 30: 32 (order=0) -> 31 (order=32);
        // orphan parent_id=999 treated as root (40, order=20).
        let input = vec![
            channel_stub(20, 0, Some(30), "Third"),
            channel_stub(31, 30, Some(32), "Sub-2"),
            channel_stub(30, 0, Some(10), "Second"),
            channel_stub(32, 30, Some(0), "Sub-1"),
            channel_stub(40, 999, Some(20), "OrphanRoot"),
            channel_stub(10, 0, Some(0), "First"),
        ];
        let ids: Vec<u64> = order_channels(input).into_iter().map(|c| c.id).collect();
        assert_eq!(ids, vec![10, 30, 32, 31, 20, 40]);

        // Missing predecessor, unlinked (order=None), duplicate predecessor, and cycle fallback.
        let malformed = vec![
            channel_stub(5, 0, Some(6), "CycleB"),
            channel_stub(6, 0, Some(5), "CycleA"),
            channel_stub(4, 0, None, "Unlinked"),
            channel_stub(3, 0, Some(999), "MissingPred"),
            channel_stub(2, 0, Some(1), "Dup1"),
            channel_stub(7, 0, Some(1), "Dup2"),
            channel_stub(1, 0, Some(0), "Head"),
        ];
        let malformed_ids: Vec<u64> = order_channels(malformed)
            .into_iter()
            .map(|c| c.id)
            .collect();
        assert_eq!(malformed_ids, vec![3, 1, 2, 7, 4, 5, 6]);
    }

    #[test]
    fn sort_clients_orders_by_talk_power_desc_then_nickname_ci_then_id() {
        let mut clients = vec![
            ClientView {
                id: 5,
                nickname: "charlie".into(),
                talk_power: 0,
                ..ClientView::default()
            },
            ClientView {
                id: 4,
                nickname: "Bob".into(),
                talk_power: 75,
                ..ClientView::default()
            },
            ClientView {
                id: 3,
                nickname: "alice".into(),
                talk_power: 75,
                ..ClientView::default()
            },
            ClientView {
                id: 2,
                nickname: "Alpha".into(),
                talk_power: 0,
                ..ClientView::default()
            },
            ClientView {
                id: 1,
                nickname: "alpha".into(),
                talk_power: 0,
                ..ClientView::default()
            },
            ClientView {
                id: 6,
                nickname: "Admin".into(),
                talk_power: 100,
                ..ClientView::default()
            },
        ];
        sort_clients(&mut clients);
        let ids: Vec<i32> = clients.into_iter().map(|c| c.id).collect();
        assert_eq!(ids, vec![6, 3, 4, 1, 2, 5]);
    }

    #[test]
    fn apply_changes_updates_and_clears_extended_fields_via_tristate_patch() {
        let mut row = ClientView {
            id: 9,
            nickname: "OldName".into(),
            uid: "uid-9".into(),
            channel_id: 5,
            talk_power: 10,
            away: Some(true),
            away_message: Some("lunch".into()),
            has_input_hardware: Some(true),
            has_output_hardware: Some(true),
            output_only_muted: Some(false),
            country: Some("US".into()),
            server_groups: vec![6, 8],
            ..ClientView::default()
        };
        let changes = tsclient_rs::ClientChanges {
            nickname: Some("NewName".into()),
            channel_id: Some(99),
            talk_power: tsclient_rs::Patch::Set(75),
            input_hardware: tsclient_rs::Patch::Set(false),
            output_only_muted: tsclient_rs::Patch::Set(true),
            away: tsclient_rs::Patch::Set(false),
            away_message: tsclient_rs::Patch::Clear,
            country: tsclient_rs::Patch::Clear,
            server_groups: tsclient_rs::Patch::Set(vec![6]),
            ..Default::default()
        };
        let original_channel = row.channel_id;
        apply_changes_to_client_view(&mut row, &changes);
        assert_eq!(row.channel_id, original_channel);
        assert_eq!(row.nickname, "NewName");
        assert_eq!(row.talk_power, 75);
        assert_eq!(row.has_input_hardware, Some(false));
        assert_eq!(row.has_output_hardware, Some(true));
        assert_eq!(row.output_only_muted, Some(true));
        assert_eq!(row.away, Some(false));
        assert_eq!(row.away_message, None);
        assert_eq!(row.country, None);
        assert_eq!(row.server_groups, vec![6]);
    }

    #[test]
    fn channel_changes_and_merge_channels_never_resurrect_cleared_fields() {
        let mut row = ChannelView {
            icon_id: Some(99),
            id: 10,
            parent_id: 0,
            order: Some(1),
            name: "Alpha".into(),
            description: "Old topic".into(),
            max_clients: Some(8),
            max_clients_limited: Some(true),
            password_protected: Some(true),
        };
        let changes = tsclient_rs::ChannelChanges {
            name: Some("Beta".into()),
            icon_id: tsclient_rs::Patch::Clear,
            max_clients: Some(-1),
            is_max_clients_unlimited: tsclient_rs::Patch::Set(true),
            has_password: Some(false),
            topic: Some(String::new()),
            ..Default::default()
        };
        apply_channel_changes_to_view(&mut row, &changes);
        assert_eq!(row.name, "Beta");
        assert_eq!(row.icon_id, None);
        assert_eq!(row.max_clients, None);
        assert_eq!(row.max_clients_limited, Some(false));
        assert_eq!(row.password_protected, Some(false));
        assert_eq!(row.description, "");

        // merge_channels 在新快照已明确清空 icon_id / max_clients 时，也不得复活旧值。
        let prev = vec![ChannelView {
            icon_id: Some(77),
            id: 10,
            parent_id: 0,
            order: Some(1),
            name: "Alpha".into(),
            description: "Old".into(),
            max_clients: Some(5),
            max_clients_limited: Some(true),
            password_protected: Some(true),
        }];
        let incoming = vec![ChannelView {
            icon_id: None,
            id: 10,
            parent_id: 0,
            order: Some(1),
            name: "Alpha".into(),
            description: String::new(),
            max_clients: None,
            max_clients_limited: Some(false),
            password_protected: Some(false),
        }];
        let merged = merge_channels(incoming, &prev);
        assert_eq!(merged[0].icon_id, None);
        assert_eq!(merged[0].max_clients, None);
        assert_eq!(merged[0].max_clients_limited, Some(false));
        assert_eq!(merged[0].password_protected, Some(false));
    }

    #[test]
    fn server_query_flag_maps_from_client_info_and_survives_updates_and_merges() {
        let query = ClientView::from(ClientInfo {
            r#type: tsclient_rs::ClientType::Query as i32,
            uid: Some("serveradmin".into()),
            ..client_info(20, 5, "serveradmin")
        });
        assert!(query.is_server_query);
        assert_eq!(query.client_type, ClientType::Standard);

        let voice = ClientView::from(ClientInfo {
            r#type: tsclient_rs::ClientType::Voice as i32,
            uid: Some("voice-uid".into()),
            ..client_info(21, 5, "Alice")
        });
        assert!(!voice.is_server_query);

        // apply_changes_to_client_view updates only when changes.r#type is Some.
        let mut updated = query.clone();
        apply_changes_to_client_view(
            &mut updated,
            &tsclient_rs::ClientChanges {
                nickname: Some("QueryRenamed".into()),
                ..Default::default()
            },
        );
        assert!(updated.is_server_query);
        assert_eq!(updated.nickname, "QueryRenamed");

        apply_changes_to_client_view(
            &mut updated,
            &tsclient_rs::ClientChanges {
                r#type: Some(tsclient_rs::ClientType::Voice as i32),
                ..Default::default()
            },
        );
        assert!(!updated.is_server_query);

        // merge_client_from_current preserves prev.is_server_query when changes.r#type is None,
        // even if current.r#type defaulted to 0.
        let merged_from_current = merge_client_from_current(
            ClientView::from(ClientInfo {
                r#type: 0,
                uid: Some("serveradmin".into()),
                ..client_info(20, 5, "serveradmin2")
            }),
            &query,
            &tsclient_rs::ClientChanges {
                nickname: Some("serveradmin2".into()),
                r#type: None,
                ..Default::default()
            },
            false,
        );
        assert!(merged_from_current.is_server_query);

        // When changes.r#type is None and prev.is_server_query is false, current's Query flag is kept.
        let current_query_preserved = merge_client_from_current(
            ClientView::from(ClientInfo {
                r#type: tsclient_rs::ClientType::Query as i32,
                uid: Some("serveradmin".into()),
                ..client_info(20, 5, "serveradmin")
            }),
            &ClientView {
                id: 20,
                nickname: "serveradmin".into(),
                uid: "serveradmin".into(),
                channel_id: 5,
                is_server_query: false,
                ..ClientView::default()
            },
            &tsclient_rs::ClientChanges {
                nickname: Some("serveradmin".into()),
                r#type: None,
                ..Default::default()
            },
            false,
        );
        assert!(current_query_preserved.is_server_query);

        // Explicit changes.r#type overrides prev.is_server_query.
        let demoted = merge_client_from_current(
            ClientView::from(ClientInfo {
                r#type: 0,
                uid: Some("serveradmin".into()),
                ..client_info(20, 5, "serveradmin2")
            }),
            &query,
            &tsclient_rs::ClientChanges {
                r#type: Some(0),
                ..Default::default()
            },
            false,
        );
        assert!(!demoted.is_server_query);

        // merge_clients preserves is_server_query for same identity, but does not leak across UID reuse.
        let same_uid_incoming = vec![ClientView {
            id: 20,
            nickname: "serveradmin".into(),
            uid: "serveradmin".into(),
            channel_id: 5,
            is_server_query: false,
            ..ClientView::default()
        }];
        let merged_same = merge_clients(same_uid_incoming, std::slice::from_ref(&query), true, 5);
        assert!(merged_same[0].is_server_query);

        let reused_clid_incoming = vec![ClientView {
            id: 20,
            nickname: "Bob".into(),
            uid: "bob-uid".into(),
            channel_id: 5,
            is_server_query: false,
            ..ClientView::default()
        }];
        let merged_reused =
            merge_clients(reused_clid_incoming, std::slice::from_ref(&query), true, 5);
        assert!(!merged_reused[0].is_server_query);

        // Empty UID on either side must not contaminate a different voice client reusing the clid.
        let query_without_uid = ClientView {
            id: 20,
            nickname: "serveradmin".into(),
            uid: String::new(),
            channel_id: 5,
            is_server_query: true,
            ..ClientView::default()
        };
        let voice_with_uid = vec![ClientView {
            id: 20,
            nickname: "Bob".into(),
            uid: "bob-uid".into(),
            channel_id: 5,
            is_server_query: false,
            ..ClientView::default()
        }];
        assert!(
            !merge_clients(
                voice_with_uid,
                std::slice::from_ref(&query_without_uid),
                true,
                5
            )[0]
            .is_server_query
        );

        let voice_without_uid_different_nick = vec![ClientView {
            id: 20,
            nickname: "Bob".into(),
            uid: String::new(),
            channel_id: 5,
            is_server_query: false,
            ..ClientView::default()
        }];
        assert!(
            !merge_clients(
                voice_without_uid_different_nick.clone(),
                std::slice::from_ref(&query),
                true,
                5
            )[0]
            .is_server_query
        );
        assert!(
            !merge_clients(
                voice_without_uid_different_nick,
                std::slice::from_ref(&query_without_uid),
                true,
                5
            )[0]
            .is_server_query
        );

        // Both empty UIDs with identical non-empty nickname still preserve is_server_query.
        let same_nick_empty_uid = vec![ClientView {
            id: 20,
            nickname: "serveradmin".into(),
            uid: String::new(),
            channel_id: 5,
            is_server_query: false,
            ..ClientView::default()
        }];
        assert!(
            merge_clients(
                same_nick_empty_uid,
                std::slice::from_ref(&query_without_uid),
                true,
                5
            )[0]
            .is_server_query
        );

        // merged_clients retains Query type if either listed or directory reports Query.
        let listed = vec![ClientInfo {
            r#type: 0,
            uid: Some("serveradmin".into()),
            ..client_info(20, 5, "serveradmin")
        }];
        let directory = vec![ClientInfo {
            r#type: tsclient_rs::ClientType::Query as i32,
            uid: Some("serveradmin".into()),
            ..client_info(20, 5, "serveradmin")
        }];
        let rows = merged_clients(listed, directory);
        assert_eq!(rows.len(), 1);
        assert!(rows[0].is_server_query);
    }

    #[test]
    fn client_merges_do_not_resurrect_empty_server_groups_or_stale_channel_groups() {
        let prev = ClientView {
            id: 7,
            uid: "u7".into(),
            nickname: "Alice".into(),
            channel_id: 5,
            server_groups: vec![6, 8],
            channel_group_id: Some(5),
            channel_group_inherited_channel_id: Some(2),
            ..ClientView::default()
        };

        // 1. merge_clients: empty server_groups on fresh authoritative row must not resurrect prev,
        //    and cross-channel move must not carry over channel_group_id / inherited_channel_id.
        let moved_incoming = vec![ClientView {
            id: 7,
            uid: "u7".into(),
            nickname: "Alice".into(),
            channel_id: 10,
            server_groups: Vec::new(),
            channel_group_id: None,
            channel_group_inherited_channel_id: None,
            ..ClientView::default()
        }];
        let merged = merge_clients(moved_incoming, std::slice::from_ref(&prev), true, 5);
        assert!(merged[0].server_groups.is_empty());
        assert_eq!(merged[0].channel_group_id, None);
        assert_eq!(merged[0].channel_group_inherited_channel_id, None);

        // 2. merged_clients: different channel_id between list_clients and ViewStore must not copy
        //    stale channel_group_id or inherited_channel_id from ViewStore.
        let listed = vec![ClientInfo {
            id: 7,
            uid: Some("u7".into()),
            nickname: "Alice".into(),
            channel_id: 10,
            server_groups: Some(Vec::new()),
            channel_group_id: None,
            channel_group_inherited_channel_id: None,
            ..Default::default()
        }];
        let directory = vec![ClientInfo {
            id: 7,
            uid: Some("u7".into()),
            nickname: "Alice".into(),
            channel_id: 5,
            server_groups: Some(vec![6, 8]),
            channel_group_id: Some(5),
            channel_group_inherited_channel_id: Some(2),
            ..Default::default()
        }];
        let combined = merged_clients(listed, directory);
        assert!(combined[0].server_groups.is_empty());
        assert_eq!(combined[0].channel_group_id, None);
        assert_eq!(combined[0].channel_group_inherited_channel_id, None);

        // 3. merge_client_from_current: channel change does not carry over channel group, and
        //    explicit Patch::Clear does not resurrect prev.server_groups.
        let updated = merge_client_from_current(
            ClientView {
                id: 7,
                uid: "u7".into(),
                nickname: "Alice".into(),
                channel_id: 10,
                server_groups: Vec::new(),
                channel_group_id: None,
                channel_group_inherited_channel_id: None,
                ..ClientView::default()
            },
            &prev,
            &tsclient_rs::ClientChanges {
                server_groups: tsclient_rs::Patch::Clear,
                ..Default::default()
            },
            false,
        );
        assert!(updated.server_groups.is_empty());
        assert_eq!(updated.channel_group_id, None);
        assert_eq!(updated.channel_group_inherited_channel_id, None);
    }

    #[test]
    fn channel_group_and_inherited_channel_id_merge_atomically_across_all_paths() {
        let prev = ClientView {
            id: 7,
            uid: "u7".into(),
            nickname: "Alice".into(),
            channel_id: 5,
            channel_group_id: Some(5),
            channel_group_inherited_channel_id: Some(2),
            ..ClientView::default()
        };

        // 1. merge_clients: pinning (cgid=5, inh=Some(2)) -> (cgid=5, inh=None) and
        //    changing (cgid=5, inh=Some(2)) -> (cgid=9, inh=None) must NOT resurrect Some(2).
        let pinned = merge_clients(
            vec![ClientView {
                channel_group_id: Some(5),
                channel_group_inherited_channel_id: None,
                ..prev.clone()
            }],
            std::slice::from_ref(&prev),
            true,
            5,
        );
        assert_eq!(pinned[0].channel_group_id, Some(5));
        assert_eq!(pinned[0].channel_group_inherited_channel_id, None);

        let changed = merge_clients(
            vec![ClientView {
                channel_group_id: Some(9),
                channel_group_inherited_channel_id: None,
                ..prev.clone()
            }],
            std::slice::from_ref(&prev),
            true,
            5,
        );
        assert_eq!(changed[0].channel_group_id, Some(9));
        assert_eq!(changed[0].channel_group_inherited_channel_id, None);

        // 2. merged_clients: explicit direct cgid=5 with inh=Some(0) or changed cgid=9 with inh=None
        //    must NOT resurrect stale dir inh=Some(2).
        let dir = vec![ClientInfo {
            id: 7,
            uid: Some("u7".into()),
            nickname: "Alice".into(),
            channel_id: 5,
            channel_group_id: Some(5),
            channel_group_inherited_channel_id: Some(2),
            ..Default::default()
        }];
        let pinned_listed = vec![ClientInfo {
            id: 7,
            uid: Some("u7".into()),
            nickname: "Alice".into(),
            channel_id: 5,
            channel_group_id: Some(5),
            channel_group_inherited_channel_id: Some(0),
            ..Default::default()
        }];
        let merged_pinned = merged_clients(pinned_listed, dir.clone());
        assert_eq!(merged_pinned[0].channel_group_id, Some(5));
        assert_eq!(merged_pinned[0].channel_group_inherited_channel_id, None);

        let changed_listed = vec![ClientInfo {
            id: 7,
            uid: Some("u7".into()),
            nickname: "Alice".into(),
            channel_id: 5,
            channel_group_id: Some(9),
            channel_group_inherited_channel_id: None,
            ..Default::default()
        }];
        let merged_changed = merged_clients(changed_listed, dir);
        assert_eq!(merged_changed[0].channel_group_id, Some(9));
        assert_eq!(merged_changed[0].channel_group_inherited_channel_id, None);

        // 3. merge_client_from_current: changing channel_group_id (Set(9) or Clear) while
        //    channel_group_inherited_channel_id is Unchanged must clear stale Some(2).
        let current_with_stale_inh = ClientView {
            channel_group_id: Some(9),
            channel_group_inherited_channel_id: Some(2),
            ..prev.clone()
        };
        let from_set = merge_client_from_current(
            current_with_stale_inh.clone(),
            &prev,
            &tsclient_rs::ClientChanges {
                channel_group_id: tsclient_rs::Patch::Set(9),
                ..Default::default()
            },
            false,
        );
        assert_eq!(from_set.channel_group_id, Some(9));
        assert_eq!(from_set.channel_group_inherited_channel_id, None);

        let from_clear = merge_client_from_current(
            current_with_stale_inh,
            &prev,
            &tsclient_rs::ClientChanges {
                channel_group_id: tsclient_rs::Patch::Clear,
                ..Default::default()
            },
            false,
        );
        assert_eq!(from_clear.channel_group_id, None);
        assert_eq!(from_clear.channel_group_inherited_channel_id, None);

        // Pinning via current=(cgid=5, inh=None) with Unchanged patches must NOT resurrect prev Some(2).
        let from_pin = merge_client_from_current(
            ClientView {
                channel_group_id: Some(5),
                channel_group_inherited_channel_id: None,
                ..prev.clone()
            },
            &prev,
            &tsclient_rs::ClientChanges::default(),
            false,
        );
        assert_eq!(from_pin.channel_group_id, Some(5));
        assert_eq!(from_pin.channel_group_inherited_channel_id, None);

        // 4. apply_changes_to_client_view: changing cgid clears stale inherited_channel_id.
        let mut applied = prev;
        apply_changes_to_client_view(
            &mut applied,
            &tsclient_rs::ClientChanges {
                channel_group_id: tsclient_rs::Patch::Set(9),
                ..Default::default()
            },
        );
        assert_eq!(applied.channel_group_id, Some(9));
        assert_eq!(applied.channel_group_inherited_channel_id, None);
    }
}
