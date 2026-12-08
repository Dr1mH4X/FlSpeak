use std::collections::HashSet;

use super::*;

#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub(super) struct ChannelMetadata {
    pub(super) order: Option<u64>,
    pub(super) description: Option<String>,
    pub(super) codec: Option<i32>,
    pub(super) max_clients: Option<u16>,
    pub(super) max_clients_limited: Option<bool>,
    pub(super) password_protected: Option<bool>,
}

#[derive(Debug)]
pub(super) struct ChannelDirectory {
    pub(super) channels: Vec<ChannelView>,
    pub(super) codecs: Option<HashMap<u64, i32>>,
    pub(super) metadata_error: Option<String>,
}

pub(super) fn directory_from_channels(
    channels: Vec<ChannelInfo>,
    metadata_error: Option<String>,
) -> ChannelDirectory {
    let codecs: HashMap<u64, i32> = channels
        .iter()
        .filter_map(|channel| channel.codec.map(|codec| (channel.id, codec)))
        .collect();
    let channels: Vec<ChannelView> = channels
        .into_iter()
        .map(|channel| channel_view(channel, None))
        .collect();
    ChannelDirectory {
        channels: order_channels(channels),
        codecs: (!codecs.is_empty()).then_some(codecs),
        metadata_error,
    }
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
    incoming_codecs: HashMap<u64, i32>,
    previous_channels: &[ChannelView],
    existing_codecs: &HashMap<u64, i32>,
) -> (Vec<ChannelView>, HashMap<u64, i32>) {
    let prev_by_id: HashMap<u64, &ChannelView> = previous_channels
        .iter()
        .map(|channel| (channel.id, channel))
        .collect();
    let mut merged_channels = Vec::with_capacity(incoming_channels.len());
    let mut merged_codecs = HashMap::new();

    for mut channel in incoming_channels {
        if let Some(prev) = prev_by_id.get(&channel.id) {
            channel.order = channel.order.or(prev.order);
            channel.icon_id = channel.icon_id.or(prev.icon_id);
            channel.max_clients = channel.max_clients.or(prev.max_clients);
            channel.max_clients_limited = channel.max_clients_limited.or(prev.max_clients_limited);
            channel.password_protected = channel.password_protected.or(prev.password_protected);
        }
        if let Some(codec) = incoming_codecs
            .get(&channel.id)
            .copied()
            .or_else(|| existing_codecs.get(&channel.id).copied())
        {
            merged_codecs.insert(channel.id, codec);
        }
        merged_channels.push(channel);
    }

    (order_channels(merged_channels), merged_codecs)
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

pub(super) fn apply_changes_to_client_view(
    row: &mut ClientView,
    changes: &tsclient_rs::ClientChanges,
    is_self: bool,
) {
    use tsclient_rs::Patch;

    if let Some(ref nickname) = changes.nickname {
        row.nickname = nickname.clone();
    }
    match &changes.uid {
        Patch::Set(uid) => row.uid = uid.clone(),
        Patch::Clear => row.uid.clear(),
        Patch::Unchanged => {}
    }
    if let Some(cid) = changes.channel_id
        && cid != 0
        && (!is_self || row.channel_id == 0)
    {
        row.channel_id = cid;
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
    changes.channel_group_id.apply_to(&mut row.channel_group_id);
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
    if changes.channel_group_id.is_unchanged() {
        row.channel_group_id = row.channel_group_id.or(prev.channel_group_id);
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
            if client.nickname.is_empty() && !prev.nickname.is_empty() {
                client.nickname = prev.nickname.clone();
            }
            if client.uid.is_empty() && !prev.uid.is_empty() {
                client.uid = prev.uid.clone();
            }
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
            client.channel_group_id = client.channel_group_id.or(prev.channel_group_id);
            if client.server_groups.is_empty() && !prev.server_groups.is_empty() {
                client.server_groups = prev.server_groups.clone();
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

pub(super) fn parse_channel_metadata(
    rows: &[HashMap<String, String>],
) -> HashMap<u64, ChannelMetadata> {
    let mut channels = HashMap::new();
    for row in rows {
        let Some(cid) = row.get("cid").and_then(|value| value.parse::<u64>().ok()) else {
            continue;
        };
        let max_clients_limited = match row
            .get("channel_flag_maxclients_unlimited")
            .map(String::as_str)
        {
            Some("0") => Some(true),
            Some("1") => Some(false),
            _ => None,
        };
        let password_protected = match row.get("channel_flag_password").map(String::as_str) {
            Some("0") => Some(false),
            Some("1") => Some(true),
            _ => None,
        };
        channels.insert(
            cid,
            ChannelMetadata {
                order: row
                    .get("channel_order")
                    .and_then(|value| value.parse::<u64>().ok()),
                description: row
                    .get("channel_description")
                    .or_else(|| row.get("channel_topic"))
                    .cloned(),
                codec: row
                    .get("channel_codec")
                    .and_then(|value| value.parse::<i32>().ok()),
                max_clients: row
                    .get("channel_maxclients")
                    .and_then(|value| value.parse::<u16>().ok()),
                max_clients_limited,
                password_protected,
            },
        );
    }
    channels
}

pub(super) fn channel_view(
    channel: ChannelInfo,
    metadata: Option<&ChannelMetadata>,
) -> ChannelView {
    let metadata = metadata.cloned().unwrap_or_default();
    ChannelView {
        icon_id: channel.icon_id,
        id: channel.id,
        parent_id: channel.parent_id,
        order: metadata.order.or(Some(channel.order)),
        name: channel.name,
        description: crate::text_format::bbcode_to_markdown(
            metadata
                .description
                .as_deref()
                .unwrap_or(&channel.description),
        ),
        max_clients: metadata.max_clients.or(channel.max_clients),
        max_clients_limited: metadata.max_clients_limited.or(channel.max_clients_limited),
        password_protected: metadata.password_protected.or(channel.password_protected),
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
            info.channel_group_id = info.channel_group_id.or(dir.channel_group_id);
            info.server_groups = info.server_groups.or(dir.server_groups);
            info.country = info.country.or(dir.country);
            info.is_streaming = dir.is_streaming.or(info.is_streaming);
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
            channel_group_id: info.channel_group_id,
            server_groups: info.server_groups.unwrap_or_default(),
            country: info.country,
            is_streaming: info.is_streaming.unwrap_or(false),
            client_type: ClientType::Standard,
            app_name: None,
            app_version: None,
            capabilities: Vec::new(),
            bot_commands: Vec::new(),
            bot_commands_loaded: false,
            bot_command_prefix: None,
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
    fn channel_flags_codec_and_public_metadata_are_parsed() {
        let mut first = HashMap::new();
        first.insert("cid".to_string(), "7".to_string());
        first.insert("channel_order".to_string(), "3".to_string());
        first.insert("channel_topic".to_string(), "Welcome".to_string());
        first.insert(
            "channel_description".to_string(),
            "Full description".to_string(),
        );
        first.insert("channel_maxclients".to_string(), "25".to_string());
        first.insert(
            "channel_flag_maxclients_unlimited".to_string(),
            "0".to_string(),
        );
        first.insert("channel_flag_password".to_string(), "1".to_string());
        first.insert("channel_codec".to_string(), "5".to_string());
        let mut second = HashMap::new();
        second.insert("cid".to_string(), "8".to_string());
        second.insert(
            "channel_flag_maxclients_unlimited".to_string(),
            "1".to_string(),
        );
        second.insert("channel_codec".to_string(), "not-a-number".to_string());
        let mut third = HashMap::new();
        third.insert("channel_codec".to_string(), "4".to_string());

        let metadata = parse_channel_metadata(&[first, second, third]);
        let first = metadata.get(&7).expect("first channel");
        assert_eq!(first.order, Some(3));
        assert_eq!(first.description.as_deref(), Some("Full description"));
        assert_eq!(first.codec, Some(5));
        assert_eq!(first.max_clients, Some(25));
        assert_eq!(first.max_clients_limited, Some(true));
        assert_eq!(first.password_protected, Some(true));

        let second = metadata.get(&8).expect("second channel");
        assert_eq!(second.codec, None);
        assert_eq!(second.max_clients_limited, Some(false));
        assert_eq!(metadata.len(), 2);
    }

    #[test]
    fn channel_view_merges_directory_rows_with_optional_flags() {
        let channel = ChannelInfo {
            icon_id: Some(3763318035),
            id: 9,
            parent_id: 2,
            order: 1,
            name: "Lobby".to_string(),
            description: String::new(),
            password_protected: None,
            max_clients: None,
            max_clients_limited: None,
            codec: None,
        };
        let metadata = ChannelMetadata {
            order: Some(12),
            description: Some("Public topic".to_string()),
            max_clients: Some(10),
            max_clients_limited: Some(true),
            password_protected: Some(false),
            ..ChannelMetadata::default()
        };

        let view = channel_view(channel.clone(), Some(&metadata));
        assert_eq!(view.icon_id, Some(3763318035));
        assert_eq!(view.order, Some(12));
        assert_eq!(view.description, "Public topic");
        assert_eq!(view.max_clients, Some(10));
        assert_eq!(view.max_clients_limited, Some(true));
        assert_eq!(view.password_protected, Some(false));

        let fallback = channel_view(channel, None);
        assert_eq!(fallback.order, Some(1));
        assert_eq!(fallback.password_protected, None);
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
            talk_power: tsclient_rs::Patch::Set(75),
            input_hardware: tsclient_rs::Patch::Set(false),
            output_only_muted: tsclient_rs::Patch::Set(true),
            away: tsclient_rs::Patch::Set(false),
            away_message: tsclient_rs::Patch::Clear,
            country: tsclient_rs::Patch::Clear,
            server_groups: tsclient_rs::Patch::Set(vec![6]),
            ..Default::default()
        };
        apply_changes_to_client_view(&mut row, &changes, false);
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
}
