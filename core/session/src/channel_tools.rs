use std::{
    collections::{HashMap, HashSet},
    time::{Duration, Instant},
};

use tsclient_rs::Client;

use crate::SessionError;

type Row = HashMap<String, String>;

#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct AccessView {
    pub member_add_power: Option<i32>,
    pub member_remove_power: Option<i32>,
    pub kick_channel_power: Option<i32>,
    pub kick_server_power: Option<i32>,
    pub can_manage_members: bool,
    pub can_kick_channel: bool,
    pub can_kick_server: bool,
    pub connection_epoch: Option<u64>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum KickTarget {
    Channel,
    Server,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum GroupKind {
    Server,
    Channel,
}

#[derive(Debug, Clone)]
pub struct MemberGroupView {
    pub channel_id: u64,
    pub id: u64,
    pub name: String,
    pub kind: GroupKind,
    pub member: bool,
    pub can_add: bool,
    pub can_remove: bool,
}

#[derive(Debug, Clone)]
pub struct ChannelFileView {
    pub name: String,
    pub path: String,
    pub directory: bool,
    pub size: u64,
}

#[derive(Default)]
pub(crate) struct ChannelTools {
    permission_ids: Option<HashMap<String, u32>>,
    definitions: Option<(Instant, Vec<GroupDefinition>)>,
}

#[derive(Debug, Clone)]
pub(crate) struct GroupDefinition {
    id: u64,
    name: String,
    kind: GroupKind,
    needed_add: Option<i32>,
    needed_remove: Option<i32>,
    persistent: bool,
}

pub(crate) fn protocol_error(error: tsclient_rs::Error) -> SessionError {
    match error {
        tsclient_rs::Error::ServerError { ref id, .. } if id == "781" => {
            SessionError::ChannelPasswordRequired
        }
        tsclient_rs::Error::ServerError { ref id, .. } if id == "1028" => {
            SessionError::ServerPasswordRequired
        }
        tsclient_rs::Error::ServerError { ref id, .. } if id == "3840" => {
            SessionError::PrivilegeKeyInvalid
        }
        tsclient_rs::Error::CommandTimeout { .. } => SessionError::Timeout,
        error => SessionError::Protocol(error.to_string()),
    }
}

pub(crate) fn privilege_key_error(error: tsclient_rs::Error) -> SessionError {
    match error {
        tsclient_rs::Error::ServerError { ref id, .. } if id == "3840" => {
            SessionError::PrivilegeKeyInvalid
        }
        tsclient_rs::Error::ServerError { ref id, .. } if id == "2568" => {
            SessionError::PrivilegeKeyPermissionDenied
        }
        error => protocol_error(error),
    }
}

async fn query(client: &Client, command: &str) -> Result<Vec<Row>, SessionError> {
    client
        .exec_command_with_response(command, 15_000)
        .await
        .map_err(protocol_error)
}

impl ChannelTools {
    pub(crate) fn reset_definitions(&mut self) {
        self.definitions = None;
    }

    async fn ensure_permission_ids(
        &mut self,
        client: &Client,
    ) -> Result<&HashMap<String, u32>, SessionError> {
        if self.permission_ids.is_none() {
            let rows = query(client, "permissionlist").await?;
            let mut ids = HashMap::new();
            for (index, row) in rows
                .iter()
                .filter(|row| row.contains_key("permname"))
                .enumerate()
            {
                let id = match row.get("permid") {
                    Some(id) => id
                        .parse::<u32>()
                        .map_err(|_| SessionError::Protocol("invalid permission id".into()))?,
                    None => u32::try_from(index + 1)
                        .map_err(|_| SessionError::Protocol("too many permissions".into()))?,
                };
                ids.insert(row["permname"].clone(), id);
            }
            self.permission_ids = Some(ids);
        }
        self.permission_ids
            .as_ref()
            .ok_or_else(|| SessionError::Protocol("permission list unavailable".into()))
    }
    async fn ensure_definitions(
        &mut self,
        client: &Client,
    ) -> Result<&[GroupDefinition], SessionError> {
        let fresh = matches!(&self.definitions, Some((loaded, _)) if loaded.elapsed() < Duration::from_secs(30));
        if !fresh {
            let groups_loaded = client.groups_loaded();
            let view_server_groups = client.server_groups();
            let server_groups = if groups_loaded || !view_server_groups.is_empty() {
                view_server_groups
            } else {
                match tsclient_rs::list_server_groups(client).await {
                    Ok(groups) => groups,
                    Err(err)
                        if err.is_server_error_code(
                            tsclient_rs::ErrorCode::PermissionsClientInsufficient,
                        ) =>
                    {
                        Vec::new()
                    }
                    Err(error) => return Err(protocol_error(error)),
                }
            };
            let view_channel_groups = client.channel_groups();
            let channel_groups = if groups_loaded || !view_channel_groups.is_empty() {
                view_channel_groups
            } else {
                match tsclient_rs::list_channel_groups(client).await {
                    Ok(groups) => groups,
                    Err(err)
                        if err.is_server_error_code(
                            tsclient_rs::ErrorCode::PermissionsClientInsufficient,
                        ) =>
                    {
                        Vec::new()
                    }
                    Err(error) => return Err(protocol_error(error)),
                }
            };
            let definitions = definitions_from_groups(&server_groups, &channel_groups);
            self.definitions = Some((Instant::now(), definitions));
        }
        Ok(self
            .definitions
            .as_ref()
            .expect("definitions loaded")
            .1
            .as_slice())
    }
}

pub(crate) fn definitions_from_groups(
    server_groups: &[tsclient_rs::ServerGroup],
    channel_groups: &[tsclient_rs::ChannelGroup],
) -> Vec<GroupDefinition> {
    let regular = tsclient_rs::GroupType::Regular as i32;
    let mut definitions = Vec::with_capacity(server_groups.len() + channel_groups.len());
    for group in server_groups {
        if group.group_type != regular {
            continue;
        }
        definitions.push(GroupDefinition {
            id: group.id,
            name: group.name.clone(),
            kind: GroupKind::Server,
            needed_add: Some(group.member_add_power),
            needed_remove: Some(group.member_remove_power),
            persistent: group.save_db,
        });
    }
    for group in channel_groups {
        if group.group_type != regular {
            continue;
        }
        definitions.push(GroupDefinition {
            id: group.id,
            name: group.name.clone(),
            kind: GroupKind::Channel,
            needed_add: Some(group.member_add_power),
            needed_remove: Some(group.member_remove_power),
            persistent: true,
        });
    }
    definitions
}

#[derive(Debug, Clone, Copy, Default)]
struct AccessPowers {
    member_add: Option<i32>,
    member_remove: Option<i32>,
    kick_channel: Option<i32>,
    kick_server: Option<i32>,
}

async fn access_powers(
    client: &Client,
    tools: &mut ChannelTools,
) -> Result<AccessPowers, SessionError> {
    let ids = tools.ensure_permission_ids(client).await?;
    let value = |name: &str| ids.get(name).and_then(|id| client.permission_value(*id));
    Ok(AccessPowers {
        member_add: value("i_group_member_add_power"),
        member_remove: value("i_group_member_remove_power"),
        kick_channel: value("i_client_kick_from_channel_power"),
        kick_server: value("i_client_kick_from_server_power"),
    })
}

pub(crate) fn kick_power_permitted(power: Option<i32>) -> bool {
    power.is_some_and(|power| power > 0)
}

pub(crate) fn can_manage_any_group(
    member_add_power: Option<i32>,
    member_remove_power: Option<i32>,
    definitions: &[GroupDefinition],
) -> bool {
    let server_manageable = definitions.iter().any(|definition| {
        definition.kind == GroupKind::Server
            && definition.persistent
            && (permitted(member_add_power, definition.needed_add)
                || permitted(member_remove_power, definition.needed_remove))
    });
    if server_manageable {
        return true;
    }
    let channel_add = definitions.iter().any(|definition| {
        definition.kind == GroupKind::Channel
            && definition.persistent
            && permitted(member_add_power, definition.needed_add)
    });
    let channel_remove = definitions.iter().any(|definition| {
        definition.kind == GroupKind::Channel
            && definition.persistent
            && permitted(member_remove_power, definition.needed_remove)
    });
    channel_add && channel_remove
}

pub(crate) async fn access(
    client: &Client,
    tools: &mut ChannelTools,
) -> Result<AccessView, SessionError> {
    let powers = access_powers(client, tools).await?;
    let can_kick_channel = kick_power_permitted(powers.kick_channel);
    let can_kick_server = kick_power_permitted(powers.kick_server);
    let has_any_group_power = powers.member_add.is_some_and(|power| power > 0)
        || powers.member_remove.is_some_and(|power| power > 0);
    let can_manage_members = if has_any_group_power {
        match tools.ensure_definitions(client).await {
            Ok(definitions) => {
                can_manage_any_group(powers.member_add, powers.member_remove, definitions)
            }
            Err(_) => false,
        }
    } else {
        false
    };
    Ok(AccessView {
        member_add_power: powers.member_add,
        member_remove_power: powers.member_remove,
        kick_channel_power: powers.kick_channel,
        kick_server_power: powers.kick_server,
        can_manage_members,
        can_kick_channel,
        can_kick_server,
        connection_epoch: None,
    })
}

/// 读取本端 `i_client_max_avatar_filesize`；权限列表或该权限不可用时返回 `None`。
pub(crate) async fn avatar_size_limit(client: &Client, tools: &mut ChannelTools) -> Option<i32> {
    let id = {
        let ids = tools.ensure_permission_ids(client).await.ok()?;
        *ids.get("i_client_max_avatar_filesize")?
    };
    client.permission_value(id)
}

fn number(row: &Row, key: &str) -> Result<u64, SessionError> {
    row.get(key)
        .and_then(|v| v.parse().ok())
        .ok_or_else(|| SessionError::Protocol(format!("missing or invalid {key}")))
}

async fn member(client: &Client, uid: &str, client_id: i32) -> Result<Row, SessionError> {
    if client.status() != tsclient_rs::ClientStatus::Connected {
        return Err(SessionError::NotConnected);
    }
    let found = client.client(client_id);
    let peer = kick_target(found.as_slice(), uid, client_id)?;
    let info = tsclient_rs::get_client_info(client, peer.id)
        .await
        .map_err(|error| SessionError::Protocol(format!("cannot read member details: {error}")))?;
    if info.get("client_unique_identifier").map(String::as_str) != Some(uid) {
        return Err(SessionError::Protocol("member identity changed".into()));
    }
    Ok(info)
}

fn validate_kick(
    target: KickTarget,
    power: Option<i32>,
    expected_channel: u64,
    current_channel: u64,
    is_self: bool,
) -> Result<(), SessionError> {
    if is_self {
        return Err(SessionError::Protocol("cannot kick yourself".into()));
    }
    if target == KickTarget::Channel
        && (expected_channel == 0 || current_channel != expected_channel)
    {
        return Err(SessionError::Protocol("member changed channel".into()));
    }
    if !kick_power_permitted(power) {
        return Err(SessionError::Protocol("insufficient kick power".into()));
    }
    Ok(())
}

fn kick_target<'a>(
    clients: &'a [tsclient_rs::ClientInfo],
    uid: &str,
    client_id: i32,
) -> Result<&'a tsclient_rs::ClientInfo, SessionError> {
    clients
        .iter()
        .find(|peer| {
            client_id > 0
                && !uid.is_empty()
                && peer.id == client_id
                && peer.uid.as_deref() == Some(uid)
        })
        .ok_or_else(|| SessionError::Protocol("member is offline or identity changed".into()))
}

pub(crate) async fn kick(
    client: &Client,
    tools: &mut ChannelTools,
    uid: &str,
    client_id: i32,
    channel_id: u64,
    target: KickTarget,
    reason: &str,
) -> Result<(), SessionError> {
    if reason.contains('\0') {
        return Err(SessionError::Protocol("invalid kick reason".into()));
    }
    let own = access_powers(client, tools).await?;
    if client.status() != tsclient_rs::ClientStatus::Connected {
        return Err(SessionError::NotConnected);
    }
    let found = client.client(client_id);
    let peer = kick_target(found.as_slice(), uid, client_id)?;
    let power = match target {
        KickTarget::Channel => own.kick_channel,
        KickTarget::Server => own.kick_server,
    };
    validate_kick(
        target,
        power,
        channel_id,
        peer.channel_id,
        peer.id == client.client_id(),
    )?;
    let reason_code = match target {
        KickTarget::Channel => tsclient_rs::KickReason::Channel,
        KickTarget::Server => tsclient_rs::KickReason::Server,
    };
    tsclient_rs::client_kick(client, peer.id, reason_code, reason.trim())
        .await
        .map_err(protocol_error)
}

fn permitted(power: Option<i32>, needed: Option<i32>) -> bool {
    matches!((power, needed), (Some(power), Some(needed)) if power > 0 && power >= needed)
}

async fn groups(
    client: &Client,
    info: &Row,
    tools: &mut ChannelTools,
) -> Result<Vec<MemberGroupView>, SessionError> {
    let own = access_powers(client, tools).await?;
    let definitions = tools.ensure_definitions(client).await?;
    let server_groups = info
        .get("client_servergroups")
        .map(|v| v.split(',').collect::<Vec<_>>())
        .unwrap_or_default();
    let current_channel = info
        .get("client_channel_group_id")
        .and_then(|v| v.parse::<u64>().ok());
    let mut result = Vec::new();
    for definition in definitions {
        result.push(MemberGroupView {
            channel_id: number(info, "cid")?,
            id: definition.id,
            name: definition.name.clone(),
            kind: definition.kind,
            member: if definition.kind == GroupKind::Server {
                server_groups.contains(&definition.id.to_string().as_str())
            } else {
                current_channel == Some(definition.id)
            },
            can_add: definition.persistent && permitted(own.member_add, definition.needed_add),
            can_remove: definition.persistent
                && permitted(own.member_remove, definition.needed_remove),
        });
    }
    let can_remove_current = result
        .iter()
        .any(|g| g.kind == GroupKind::Channel && g.member && g.can_remove);
    for group in &mut result {
        if group.kind == GroupKind::Channel {
            group.can_add &= can_remove_current;
        }
    }
    Ok(result)
}

pub(crate) async fn member_groups(
    client: &Client,
    uid: &str,
    client_id: i32,
    tools: &mut ChannelTools,
) -> Result<Vec<MemberGroupView>, SessionError> {
    groups(client, &member(client, uid, client_id).await?, tools).await
}

pub(crate) async fn set_member_group(
    client: &Client,
    (uid, client_id): (&str, i32),
    group_id: u64,
    channel_id: u64,
    kind: GroupKind,
    enabled: bool,
    tools: &mut ChannelTools,
) -> Result<(), SessionError> {
    let info = member(client, uid, client_id).await?;
    if kind == GroupKind::Channel && number(&info, "cid")? != channel_id {
        return Err(SessionError::Protocol("member changed channel".into()));
    }
    let available = groups(client, &info, tools).await?;
    let group = available
        .iter()
        .find(|g| g.id == group_id && g.kind == kind)
        .ok_or_else(|| SessionError::Protocol("group is unavailable".into()))?;
    if kind == GroupKind::Channel && !enabled {
        return Err(SessionError::Protocol(
            "select a replacement channel group".into(),
        ));
    }
    if group.member == enabled {
        return Ok(());
    }
    if !(if enabled {
        group.can_add
    } else {
        group.can_remove
    }) {
        return Err(SessionError::Protocol(
            "insufficient group member power".into(),
        ));
    }
    let dbid = number(&info, "client_database_id")?;
    let result = match kind {
        GroupKind::Server if enabled => {
            tsclient_rs::add_client_to_server_group(client, group_id, dbid)
                .await
                .map_err(protocol_error)
        }
        GroupKind::Server => tsclient_rs::remove_client_from_server_group(client, group_id, dbid)
            .await
            .map_err(protocol_error),
        GroupKind::Channel => {
            let cid = number(&info, "cid")?;
            tsclient_rs::set_client_channel_group(client, group_id, cid, dbid)
                .await
                .map_err(protocol_error)
        }
    };
    if result.is_err() {
        tools.definitions = None;
    }
    result
}

pub(crate) fn remote_path(path: &str) -> Result<(), SessionError> {
    if !path.starts_with('/')
        || path.contains(['\0', '\\'])
        || path.split('/').any(|part| part == ".." || part == ".")
    {
        return Err(SessionError::Transfer("invalid remote file path".into()));
    }
    Ok(())
}

fn validate_entry_name(name: &str) -> Result<(), SessionError> {
    if name.is_empty() || name == "." || name == ".." || name.contains(['/', '\\', '\0']) {
        return Err(SessionError::Transfer("invalid file name".into()));
    }
    Ok(())
}

/// 将 TS6 `list_s3_files` 返回的扁平频道路径投影为指定目录下的直接子项（文件与合成子目录）。
pub(crate) fn project_s3_directory(
    entries: &[tsclient_rs::S3FileEntry],
    requested_path: &str,
) -> Result<Vec<ChannelFileView>, SessionError> {
    remote_path(requested_path)?;
    let base = requested_path.trim_end_matches('/');
    let prefix = if base.is_empty() {
        "/".to_string()
    } else {
        format!("{base}/")
    };
    let mut dirs = HashSet::new();
    let mut views = Vec::new();
    for entry in entries {
        let normalized = if entry.path.starts_with('/') {
            entry.path.as_str()
        } else {
            continue;
        };
        let Some(rest) = normalized.strip_prefix(&prefix) else {
            continue;
        };
        if rest.is_empty() {
            continue;
        }
        if let Some((dir_name, _)) = rest.split_once('/') {
            validate_entry_name(dir_name)?;
            if dirs.insert(dir_name.to_string()) {
                let full = format!("{base}/{dir_name}");
                remote_path(&full)?;
                views.push(ChannelFileView {
                    name: dir_name.to_string(),
                    path: full,
                    directory: true,
                    size: 0,
                });
            }
        } else {
            validate_entry_name(rest)?;
            let full = format!("{base}/{rest}");
            remote_path(&full)?;
            views.push(ChannelFileView {
                name: rest.to_string(),
                path: full,
                directory: false,
                size: entry.size,
            });
        }
    }
    Ok(views)
}

pub(crate) async fn files(
    client: &Client,
    channel_id: u64,
    path: &str,
    password: &str,
) -> Result<Vec<ChannelFileView>, SessionError> {
    remote_path(path)?;
    let password = (!password.is_empty()).then(|| password.to_string());
    if client.server_capabilities().supports_s3() {
        let entries = tsclient_rs::list_s3_files(
            client,
            channel_id,
            &tsclient_rs::S3FileOptions {
                password,
                timeout_ms: Some(5_000),
            },
        )
        .await
        .map_err(protocol_error)?;
        return project_s3_directory(&entries, path);
    }

    let entries = tsclient_rs::list_files(
        client,
        channel_id,
        path,
        &tsclient_rs::FileOptions {
            password,
            timeout_ms: Some(5_000),
        },
    )
    .await
    .map_err(protocol_error)?;
    let base = path.trim_end_matches('/');
    entries
        .into_iter()
        .map(|entry| {
            validate_entry_name(&entry.name)?;
            let full = format!("{base}/{}", entry.name);
            remote_path(&full)?;
            Ok(ChannelFileView {
                name: entry.name,
                path: full,
                directory: entry.is_directory,
                size: entry.size,
            })
        })
        .collect()
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn kick_resolves_the_selected_clone_and_rejects_a_reused_client_id() {
        let peer = |id, uid: &str| tsclient_rs::ClientInfo {
            id,
            uid: Some(uid.into()),
            nickname: uid.into(),
            channel_id: 5,
            ..tsclient_rs::ClientInfo::default()
        };
        let mut clients = vec![peer(2, "same"), peer(3, "same")];
        assert_eq!(kick_target(&clients, "same", 3).unwrap().id, 3);
        clients[1] = peer(3, "different");
        assert!(kick_target(&clients, "same", 3).is_err());
        assert!(kick_target(&clients, "same", 4).is_err());
        assert!(kick_target(&clients, "", 2).is_err());
        assert!(kick_target(&clients, "same", 0).is_err());
    }
    #[test]
    fn kick_validation_rejects_stale_channels_self_and_missing_power() {
        assert!(validate_kick(KickTarget::Channel, Some(50), 3, 4, false).is_err());
        assert!(validate_kick(KickTarget::Channel, Some(50), 0, 0, false).is_err());
        for target in [KickTarget::Channel, KickTarget::Server] {
            assert!(validate_kick(target, Some(75), 3, 3, true).is_err());
            for power in [None, Some(0), Some(-1)] {
                assert!(validate_kick(target, power, 3, 3, false).is_err());
            }
            assert!(validate_kick(target, Some(50), 3, 3, false).is_ok());
        }
        assert!(validate_kick(KickTarget::Server, Some(50), 3, 4, false).is_ok());
    }
    #[test]
    fn privileges_fail_closed_and_compare_numeric_power() {
        assert!(!permitted(None, Some(0)));
        assert!(!permitted(Some(75), None));
        assert!(!permitted(Some(0), Some(0)));
        assert!(!permitted(Some(50), Some(75)));
        assert!(permitted(Some(75), Some(75)));
    }
    #[test]
    fn remote_path_validation_and_s3_directory_projection() {
        assert!(remote_path("/folder/file.txt").is_ok());
        for path in ["file", "/../file", "/a/./b", "/a\\b", "/a\0b"] {
            assert!(remote_path(path).is_err());
        }

        let entries = vec![
            tsclient_rs::S3FileEntry {
                path: "/readme.txt".into(),
                size: 42,
                modified_at: None,
            },
            tsclient_rs::S3FileEntry {
                path: "/docs/a.pdf".into(),
                size: 100,
                modified_at: None,
            },
            tsclient_rs::S3FileEntry {
                path: "/docs/sub/b.png".into(),
                size: 200,
                modified_at: None,
            },
        ];

        let root = project_s3_directory(&entries, "/").unwrap();
        assert_eq!(root.len(), 2);
        assert!(root.iter().any(|f| f.name == "readme.txt"
            && f.path == "/readme.txt"
            && !f.directory
            && f.size == 42));
        assert!(
            root.iter()
                .any(|f| f.name == "docs" && f.path == "/docs" && f.directory && f.size == 0)
        );

        let docs = project_s3_directory(&entries, "/docs").unwrap();
        assert_eq!(docs.len(), 2);
        assert!(docs.iter().any(|f| f.name == "a.pdf"
            && f.path == "/docs/a.pdf"
            && !f.directory
            && f.size == 100));
        assert!(
            docs.iter()
                .any(|f| f.name == "sub" && f.path == "/docs/sub" && f.directory && f.size == 0)
        );

        let sub = project_s3_directory(&entries, "/docs/sub").unwrap();
        assert_eq!(sub.len(), 1);
        assert_eq!(sub[0].name, "b.png");
        assert_eq!(sub[0].path, "/docs/sub/b.png");
        assert!(!sub[0].directory);
        assert_eq!(sub[0].size, 200);
    }

    #[test]
    fn definitions_from_view_store_groups_filter_regular_groups() {
        let server_groups = vec![
            tsclient_rs::ServerGroup {
                id: 1,
                name: "Template".into(),
                group_type: tsclient_rs::GroupType::Template as i32,
                save_db: true,
                member_add_power: 75,
                member_remove_power: 75,
                ..Default::default()
            },
            tsclient_rs::ServerGroup {
                id: 6,
                name: "Server Admin".into(),
                group_type: tsclient_rs::GroupType::Regular as i32,
                save_db: true,
                member_add_power: 75,
                member_remove_power: 70,
                ..Default::default()
            },
        ];
        let channel_groups = vec![tsclient_rs::ChannelGroup {
            id: 5,
            name: "Channel Admin".into(),
            group_type: tsclient_rs::GroupType::Regular as i32,
            save_db: false,
            member_add_power: 50,
            member_remove_power: 50,
            ..Default::default()
        }];
        let defs = definitions_from_groups(&server_groups, &channel_groups);
        assert_eq!(defs.len(), 2);
        assert_eq!(defs[0].id, 6);
        assert_eq!(defs[0].kind, GroupKind::Server);
        assert_eq!(defs[0].needed_add, Some(75));
        assert_eq!(defs[0].needed_remove, Some(70));
        assert!(defs[0].persistent);
        assert_eq!(defs[1].id, 5);
        assert_eq!(defs[1].kind, GroupKind::Channel);
        assert!(defs[1].persistent);
    }

    #[test]
    fn access_capabilities_check_needed_powers_and_group_persistence() {
        assert!(!kick_power_permitted(None));
        assert!(!kick_power_permitted(Some(0)));
        assert!(!kick_power_permitted(Some(-5)));
        assert!(kick_power_permitted(Some(1)));
        assert!(kick_power_permitted(Some(75)));

        let temp_group = GroupDefinition {
            id: 1,
            name: "Temp".into(),
            kind: GroupKind::Server,
            needed_add: Some(10),
            needed_remove: Some(10),
            persistent: false,
        };
        let admin_server_group = GroupDefinition {
            id: 6,
            name: "Admin".into(),
            kind: GroupKind::Server,
            needed_add: Some(75),
            needed_remove: Some(75),
            persistent: true,
        };
        let mod_channel_group = GroupDefinition {
            id: 9,
            name: "Channel Mod".into(),
            kind: GroupKind::Channel,
            needed_add: Some(50),
            needed_remove: Some(50),
            persistent: true,
        };

        // Positive raw power below needed_add/needed_remove or only non-persistent groups -> false
        assert!(!can_manage_any_group(
            Some(40),
            Some(40),
            &[temp_group.clone(), admin_server_group.clone()]
        ));
        // Channel group requires both add and remove capability
        assert!(!can_manage_any_group(
            Some(60),
            Some(0),
            std::slice::from_ref(&mod_channel_group)
        ));
        assert!(can_manage_any_group(
            Some(50),
            Some(50),
            std::slice::from_ref(&mod_channel_group)
        ));
        // Persistent server group matching add or remove power -> true
        assert!(can_manage_any_group(
            Some(75),
            Some(0),
            &[temp_group, admin_server_group]
        ));
    }
}
