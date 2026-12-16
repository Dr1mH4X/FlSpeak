use std::{
    collections::{HashMap, HashSet},
    time::{Duration, Instant},
};

use tracing::{debug, info, warn};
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

#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct ChannelFileAccessView {
    pub supports_create_directory: bool,
    pub can_browse: bool,
    pub can_upload: bool,
    pub can_download: bool,
    pub can_create_directory: bool,
    pub can_rename: bool,
    pub can_delete: bool,
}

#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct DirectorySummaryView {
    pub file_count: u64,
    pub total_bytes: u64,
    pub is_s3: bool,
}

#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct BatchFileOperationView {
    pub succeeded: u32,
    pub failed: u32,
    pub cancelled: bool,
    pub failed_paths: Vec<String>,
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

pub(crate) fn file_protocol_error(error: tsclient_rs::Error) -> SessionError {
    use tsclient_rs::ErrorCode;
    if let tsclient_rs::Error::S3Unsupported(_) = error {
        return SessionError::OperationUnsupported;
    }
    if let tsclient_rs::Error::S3Transfer(ref s3_err) = error {
        return match s3_err.status {
            Some(401 | 403) => SessionError::FilePermissionDenied,
            Some(404) => SessionError::FileNotFound,
            Some(409 | 412) => SessionError::FileAlreadyExists,
            Some(413 | 507) => SessionError::FileQuotaExceeded,
            _ => protocol_error(error),
        };
    }
    if error.is_server_error_code(ErrorCode::ChannelInvalidPassword) {
        SessionError::ChannelPasswordRequired
    } else if error.is_server_error_code(ErrorCode::FileAlreadyExists) {
        SessionError::FileAlreadyExists
    } else if error.is_server_error_code(ErrorCode::FileNotFound) {
        SessionError::FileNotFound
    } else if error.is_server_error_code(ErrorCode::FileInvalidName)
        || error.is_server_error_code(ErrorCode::FileInvalidPath)
    {
        SessionError::FileInvalidPath
    } else if error.is_server_error_code(ErrorCode::FileInvalidPermissions)
        || error.is_server_error_code(ErrorCode::PermissionsClientInsufficient)
        || error.is_server_error_code(ErrorCode::PermissionsInsufficientGroupPower)
        || error.is_server_error_code(ErrorCode::PermissionsInsufficientPermissionPower)
        || error.is_server_error_code(ErrorCode::Permissions)
    {
        SessionError::FilePermissionDenied
    } else if error.is_server_error_code(ErrorCode::FileTransferServerQuotaExceeded)
        || error.is_server_error_code(ErrorCode::FileTransferClientQuotaExceeded)
        || error.is_server_error_code(ErrorCode::FileNoSpaceLeftOnDevice)
        || error.is_server_error_code(ErrorCode::FileExceedsFileSystemMaximumSize)
    {
        SessionError::FileQuotaExceeded
    } else if error.is_server_error_code(ErrorCode::ChannelNoFileTransferSupported) {
        SessionError::OperationUnsupported
    } else {
        protocol_error(error)
    }
}

async fn query(client: &Client, command: &str) -> Result<Vec<Row>, SessionError> {
    client
        .exec_command_with_response(command, 15_000)
        .await
        .map_err(protocol_error)
}

/// `2568` (insufficient client permissions) 经 `protocol_error` 映射后仅存在于错误文本中。
fn is_insufficient_permission(error: &SessionError) -> bool {
    match error {
        SessionError::Protocol(message) => message.contains("(id=2568)"),
        SessionError::FilePermissionDenied => true,
        _ => false,
    }
}

/// 失败被降级为默认值前记录：权限不足属预期降级（DEBUG），其余协议异常记 WARN。
fn log_degraded(operation: &'static str, error: &SessionError) {
    if is_insufficient_permission(error) {
        debug!(target: "session", operation, error = %error, "operation degraded: insufficient permission");
    } else {
        warn!(target: "session", operation, error = %error, "operation degraded after failure");
    }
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
                        debug!(target: "session", group_kind = "server", code = 2568, "group list unavailable: insufficient permission");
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
                        debug!(target: "session", group_kind = "channel", code = 2568, "group list unavailable: insufficient permission");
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
    let result = access_inner(client, tools).await;
    if let Err(error) = &result {
        warn!(target: "session", operation = "access", error = %error, "operation failed");
    }
    result
}

async fn access_inner(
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
            Err(error) => {
                log_degraded("access.definitions", &error);
                false
            }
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
        let ids = match tools.ensure_permission_ids(client).await {
            Ok(ids) => ids,
            Err(error) => {
                log_degraded("avatar_size_limit", &error);
                return None;
            }
        };
        *ids.get("i_client_max_avatar_filesize")?
    };
    client.permission_value(id)
}

/// 文件传输权限对比：未授予或非正权重按无权限失败闭合；需求权重缺失时默认要求正权重。
pub(crate) fn file_power_permitted(power: Option<i32>, needed: Option<i32>) -> bool {
    match (power, needed) {
        (Some(p), Some(n)) => p > 0 && p >= n,
        (Some(p), None) => p > 0,
        (None, _) => false,
    }
}

/// 查询当前用户在指定频道下的文件操作能力与服务端特性（如 S3 不支持创建空目录）。
pub(crate) async fn channel_file_access(
    client: &Client,
    tools: &mut ChannelTools,
    channel_id: u64,
) -> Result<ChannelFileAccessView, SessionError> {
    let supports_create_directory = !client.server_capabilities().supports_s3();
    let ids = match tools.ensure_permission_ids(client).await {
        Ok(ids) => ids,
        Err(error) => {
            log_degraded("channel_file_access", &error);
            return Ok(ChannelFileAccessView {
                supports_create_directory,
                ..ChannelFileAccessView::default()
            });
        }
    };
    let ids = ids.clone();
    let own = |name: &str| ids.get(name).and_then(|id| client.permission_value(*id));

    let mut channel_needed: HashMap<String, i32> = HashMap::new();
    let channel_entries = if channel_id == 0 {
        None
    } else {
        match tsclient_rs::list_channel_permissions(
            client,
            channel_id,
            tsclient_rs::PermissionListOptions { permsid: true },
        )
        .await
        {
            Ok(entries) => Some(entries),
            Err(error) => {
                if error.server_error_code() == Some(2568) {
                    debug!(target: "session", channel_id, code = 2568, "channel permission list unavailable: insufficient permission");
                } else {
                    warn!(target: "session", channel_id, code = ?error.server_error_code(), error = %error, "channel permission list failed; using own permissions");
                }
                None
            }
        }
    };
    if let Some(entries) = channel_entries {
        let id_to_name: HashMap<u32, &str> =
            ids.iter().map(|(name, id)| (*id, name.as_str())).collect();
        for entry in entries {
            match entry.permission {
                tsclient_rs::PermissionKey::Name(name) => {
                    channel_needed.insert(name, entry.value);
                }
                tsclient_rs::PermissionKey::Id(id) => {
                    if let Some(name) = id_to_name.get(&id) {
                        channel_needed.insert((*name).to_string(), entry.value);
                    }
                }
            }
        }
    }

    let needed = |name: &str| channel_needed.get(name).copied().or_else(|| own(name));

    let can_browse = file_power_permitted(
        own("i_ft_file_browse_power"),
        needed("i_ft_needed_file_browse_power"),
    );
    let can_upload = file_power_permitted(
        own("i_ft_file_upload_power"),
        needed("i_ft_needed_file_upload_power"),
    );
    let can_download = file_power_permitted(
        own("i_ft_file_download_power"),
        needed("i_ft_needed_file_download_power"),
    );
    let can_create_directory = supports_create_directory
        && file_power_permitted(
            own("i_ft_directory_create_power"),
            needed("i_ft_needed_directory_create_power"),
        );
    let can_rename = file_power_permitted(
        own("i_ft_file_rename_power"),
        needed("i_ft_needed_file_rename_power"),
    );
    let can_delete = file_power_permitted(
        own("i_ft_file_delete_power"),
        needed("i_ft_needed_file_delete_power"),
    );

    Ok(ChannelFileAccessView {
        supports_create_directory,
        can_browse,
        can_upload,
        can_download,
        can_create_directory,
        can_rename,
        can_delete,
    })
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
    let result = kick_inner(client, tools, uid, client_id, channel_id, target, reason).await;
    match &result {
        Ok(()) => {
            info!(target: "session", target_clid = client_id, kind = ?target, channel_id, reason_len = reason.trim().len(), "client kicked");
        }
        Err(error) => {
            warn!(target: "session", operation = "kick", target_clid = client_id, kind = ?target, channel_id, reason_len = reason.len(), error = %error, "operation failed");
        }
    }
    result
}

async fn kick_inner(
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
    let result = match member(client, uid, client_id).await {
        Ok(info) => groups(client, &info, tools).await,
        Err(error) => Err(error),
    };
    if let Err(error) = &result {
        warn!(target: "session", operation = "member_groups", target_clid = client_id, error = %error, "operation failed");
    }
    result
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
    let result = set_member_group_inner(
        client,
        (uid, client_id),
        group_id,
        channel_id,
        kind,
        enabled,
        tools,
    )
    .await;
    match &result {
        Ok(Some(dbid)) => {
            info!(target: "session", target_clid = client_id, dbid, group_id, kind = ?kind, channel_id, enabled, "member group updated");
        }
        Ok(None) => {
            debug!(target: "session", target_clid = client_id, group_id, kind = ?kind, channel_id, enabled, "member group already in requested state");
        }
        Err(error) => {
            warn!(target: "session", operation = "set_member_group", target_clid = client_id, group_id, kind = ?kind, channel_id, enabled, error = %error, "operation failed");
        }
    }
    result.map(|_| ())
}

/// 成功时返回被修改成员的数据库 id；成员已处于目标状态（无变更）时返回 `None`。
async fn set_member_group_inner(
    client: &Client,
    (uid, client_id): (&str, i32),
    group_id: u64,
    channel_id: u64,
    kind: GroupKind,
    enabled: bool,
    tools: &mut ChannelTools,
) -> Result<Option<u64>, SessionError> {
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
        return Ok(None);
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
    result.map(|()| Some(dbid))
}

pub(crate) fn remote_path(path: &str) -> Result<(), SessionError> {
    if !path.starts_with('/')
        || path.contains(['\0', '\\'])
        || path
            .chars()
            .any(|ch| (ch as u32) < 0x20 || (ch as u32) == 0x7f)
        || path.split('/').any(|part| part == ".." || part == ".")
    {
        return Err(SessionError::FileInvalidPath);
    }
    if path != "/" && path.contains("//") {
        return Err(SessionError::FileInvalidPath);
    }
    Ok(())
}

/// 严格校验非根目录的远端文件或子目录路径（禁止 `/`、尾随 `/`、空段、相对段与控制字符）。
pub(crate) fn remote_file_path(path: &str) -> Result<(), SessionError> {
    remote_path(path)?;
    if path == "/" || path.ends_with('/') {
        return Err(SessionError::FileInvalidPath);
    }
    if path[1..].split('/').any(str::is_empty) {
        return Err(SessionError::FileInvalidPath);
    }
    Ok(())
}

fn validate_entry_name(name: &str) -> Result<(), SessionError> {
    if name.is_empty()
        || name == "."
        || name == ".."
        || name.contains(['/', '\\', '\0'])
        || name
            .chars()
            .any(|ch| (ch as u32) < 0x20 || (ch as u32) == 0x7f)
    {
        return Err(SessionError::FileInvalidPath);
    }
    Ok(())
}

/// 严格边界化的 S3 目录前缀：`prefix + "/"`，避免 `/docs` 误匹配 `/docs-old` 或 `/docs2`。
pub(crate) fn s3_directory_prefix(dir_path: &str) -> Result<String, SessionError> {
    remote_file_path(dir_path)?;
    Ok(format!("{dir_path}/"))
}

pub(crate) const MAX_S3_BATCH_ITEMS: usize = 20;
pub(crate) const MAX_S3_BATCH_COMMAND_BYTES: usize = 6 * 1024;
const S3_BATCH_PACE: Duration = Duration::from_millis(50);

/// 规划 S3 合成目录删除：严格按 `prefix + "/"` 匹配子对象并返回路径清单与统计摘要。
pub(crate) fn plan_s3_directory_delete(
    entries: &[tsclient_rs::S3FileEntry],
    dir_path: &str,
) -> Result<(Vec<String>, DirectorySummaryView), SessionError> {
    let prefix = s3_directory_prefix(dir_path)?;
    let mut matched = Vec::new();
    let mut total_bytes = 0u64;
    for entry in entries {
        if entry.path.starts_with(&prefix) {
            matched.push(entry.path.clone());
            total_bytes = total_bytes.saturating_add(entry.size);
        }
    }
    matched.sort();
    let summary = DirectorySummaryView {
        file_count: matched.len() as u64,
        total_bytes,
        is_s3: true,
    };
    Ok((matched, summary))
}

/// 规划 S3 合成目录重命名：阻止自包含（`/a` -> `/a/b`）并校验目标前缀及键名无冲突。
pub(crate) fn plan_s3_directory_rename(
    entries: &[tsclient_rs::S3FileEntry],
    old_path: &str,
    new_path: &str,
) -> Result<Vec<tsclient_rs::S3FileRename>, SessionError> {
    let old_prefix = s3_directory_prefix(old_path)?;
    let new_prefix = s3_directory_prefix(new_path)?;
    if old_path == new_path {
        return Err(SessionError::FileInvalidPath);
    }
    if new_path.starts_with(&old_prefix) {
        return Err(SessionError::FileInvalidPath);
    }

    let existing_keys: HashSet<&str> = entries.iter().map(|entry| entry.path.as_str()).collect();
    // 若目标路径已被非源子树内的文件或目录占用，直接拒绝避免静默覆盖。
    for entry in entries {
        if entry.path.starts_with(&old_prefix) {
            continue;
        }
        if entry.path == new_path || entry.path.starts_with(&new_prefix) {
            return Err(SessionError::FileAlreadyExists);
        }
    }

    let mut renames = Vec::new();
    for entry in entries {
        if let Some(rest) = entry.path.strip_prefix(&old_prefix) {
            let target = format!("{new_prefix}{rest}");
            remote_file_path(&target)?;
            if existing_keys.contains(target.as_str()) {
                return Err(SessionError::FileAlreadyExists);
            }
            renames.push(tsclient_rs::S3FileRename {
                old_path: entry.path.clone(),
                new_path: target,
            });
        }
    }
    renames.sort_by(|a, b| a.old_path.cmp(&b.old_path));
    if renames.is_empty() {
        return Err(SessionError::FileNotFound);
    }
    Ok(renames)
}

/// 按条目上限与 TS 转义后命令字节预算分片 `s3ft_deletefiles` 路径。
pub(crate) fn chunk_s3_delete_paths(
    paths: &[String],
    max_items: usize,
    max_command_bytes: usize,
) -> Vec<Vec<String>> {
    const HEADER_OVERHEAD: usize = 96;
    const ROW_OVERHEAD: usize = 32;
    let max_items = max_items.max(1);
    let mut chunks: Vec<Vec<String>> = Vec::new();
    let mut current: Vec<String> = Vec::new();
    let mut current_bytes = HEADER_OVERHEAD;

    for path in paths {
        let row_bytes = ROW_OVERHEAD + crate::text_format::ts_escaped_len(path);
        let exceeds_count = current.len() >= max_items;
        let exceeds_bytes =
            !current.is_empty() && current_bytes.saturating_add(row_bytes) > max_command_bytes;
        if exceeds_count || exceeds_bytes {
            chunks.push(std::mem::take(&mut current));
            current_bytes = HEADER_OVERHEAD;
        }
        current.push(path.clone());
        current_bytes = current_bytes.saturating_add(row_bytes);
    }
    if !current.is_empty() {
        chunks.push(current);
    }
    chunks
}

/// 按条目上限与 TS 转义后命令字节预算分片 `s3ft_renamefiles` 任务。
pub(crate) fn chunk_s3_renames(
    renames: &[tsclient_rs::S3FileRename],
    max_items: usize,
    max_command_bytes: usize,
) -> Vec<Vec<tsclient_rs::S3FileRename>> {
    const HEADER_OVERHEAD: usize = 96;
    const ROW_OVERHEAD: usize = 48;
    let max_items = max_items.max(1);
    let mut chunks: Vec<Vec<tsclient_rs::S3FileRename>> = Vec::new();
    let mut current: Vec<tsclient_rs::S3FileRename> = Vec::new();
    let mut current_bytes = HEADER_OVERHEAD;

    for item in renames {
        let row_bytes = ROW_OVERHEAD
            + crate::text_format::ts_escaped_len(&item.old_path)
            + crate::text_format::ts_escaped_len(&item.new_path);
        let exceeds_count = current.len() >= max_items;
        let exceeds_bytes =
            !current.is_empty() && current_bytes.saturating_add(row_bytes) > max_command_bytes;
        if exceeds_count || exceeds_bytes {
            chunks.push(std::mem::take(&mut current));
            current_bytes = HEADER_OVERHEAD;
        }
        current.push(item.clone());
        current_bytes = current_bytes.saturating_add(row_bytes);
    }
    if !current.is_empty() {
        chunks.push(current);
    }
    chunks
}

pub(crate) async fn create_directory(
    client: &Client,
    channel_id: u64,
    path: &str,
    password: &str,
) -> Result<(), SessionError> {
    let result = create_directory_inner(client, channel_id, path, password).await;
    match &result {
        Ok(()) => info!(target: "session", channel_id, path, "directory created"),
        Err(error) => {
            warn!(target: "session", operation = "create_directory", channel_id, path, error = %error, "operation failed");
        }
    }
    result
}

async fn create_directory_inner(
    client: &Client,
    channel_id: u64,
    path: &str,
    password: &str,
) -> Result<(), SessionError> {
    remote_file_path(path)?;
    if channel_id == 0 {
        return Err(SessionError::NotInChannel);
    }
    if client.server_capabilities().supports_s3() {
        return Err(SessionError::OperationUnsupported);
    }
    let password = (!password.is_empty()).then(|| password.to_string());
    tsclient_rs::create_directory(
        client,
        channel_id,
        path,
        &tsclient_rs::FileOptions {
            password,
            timeout_ms: Some(10_000),
        },
    )
    .await
    .map_err(file_protocol_error)
}

pub(crate) async fn inspect_directory(
    client: &Client,
    channel_id: u64,
    path: &str,
    password: &str,
) -> Result<DirectorySummaryView, SessionError> {
    let result = inspect_directory_inner(client, channel_id, path, password).await;
    if let Err(error) = &result {
        warn!(target: "session", operation = "inspect_directory", channel_id, path, error = %error, "operation failed");
    }
    result
}

async fn inspect_directory_inner(
    client: &Client,
    channel_id: u64,
    path: &str,
    password: &str,
) -> Result<DirectorySummaryView, SessionError> {
    remote_file_path(path)?;
    if channel_id == 0 {
        return Err(SessionError::NotInChannel);
    }
    let password = (!password.is_empty()).then(|| password.to_string());
    if client.server_capabilities().supports_s3() {
        let entries = tsclient_rs::list_s3_files(
            client,
            channel_id,
            &tsclient_rs::S3FileOptions {
                password,
                timeout_ms: Some(10_000),
            },
        )
        .await
        .map_err(file_protocol_error)?;
        let (_, summary) = plan_s3_directory_delete(&entries, path)?;
        return Ok(summary);
    }

    let entries = tsclient_rs::list_files(
        client,
        channel_id,
        path,
        &tsclient_rs::FileOptions {
            password,
            timeout_ms: Some(10_000),
        },
    )
    .await
    .map_err(file_protocol_error)?;
    let total_bytes = entries
        .iter()
        .filter(|entry| !entry.is_directory)
        .fold(0u64, |acc, entry| acc.saturating_add(entry.size));
    Ok(DirectorySummaryView {
        file_count: entries.len() as u64,
        total_bytes,
        is_s3: false,
    })
}

fn is_flood_error(error: &tsclient_rs::Error) -> bool {
    matches!(error, tsclient_rs::Error::ServerError { id, .. } if id == "524")
        || error.is_server_error_code(tsclient_rs::ErrorCode::ClientIsFlooding)
}

fn log_batch_result(
    operation: &'static str,
    channel_id: u64,
    path: &str,
    is_directory: bool,
    result: &Result<BatchFileOperationView, SessionError>,
) {
    match result {
        Ok(summary) if summary.failed > 0 || summary.cancelled => {
            warn!(target: "session", operation, channel_id, path, is_directory, succeeded = summary.succeeded, failed = summary.failed, cancelled = summary.cancelled, "file operation finished with failures or cancellation");
        }
        Ok(summary) => {
            info!(target: "session", operation, channel_id, path, is_directory, succeeded = summary.succeeded, "file operation completed");
        }
        Err(error) => {
            warn!(target: "session", operation, channel_id, path, is_directory, error = %error, "operation failed");
        }
    }
}

#[allow(clippy::too_many_arguments)]
pub(crate) async fn rename_entry(
    client: &Client,
    channel_id: u64,
    old_path: &str,
    new_path: &str,
    is_directory: bool,
    password: &str,
    abort: Option<&tsclient_rs::AbortSignal>,
    on_progress: impl FnMut(u64, u64),
) -> Result<BatchFileOperationView, SessionError> {
    let result = rename_entry_inner(
        client,
        channel_id,
        old_path,
        new_path,
        is_directory,
        password,
        abort,
        on_progress,
    )
    .await;
    log_batch_result("rename", channel_id, old_path, is_directory, &result);
    result
}

#[allow(clippy::too_many_arguments)]
async fn rename_entry_inner(
    client: &Client,
    channel_id: u64,
    old_path: &str,
    new_path: &str,
    is_directory: bool,
    password: &str,
    abort: Option<&tsclient_rs::AbortSignal>,
    mut on_progress: impl FnMut(u64, u64),
) -> Result<BatchFileOperationView, SessionError> {
    remote_file_path(old_path)?;
    remote_file_path(new_path)?;
    if channel_id == 0 {
        return Err(SessionError::NotInChannel);
    }
    if old_path == new_path {
        return Err(SessionError::FileInvalidPath);
    }
    let clean_password = (!password.is_empty()).then(|| password.to_string());

    if !client.server_capabilities().supports_s3() {
        if is_directory {
            let old_prefix = s3_directory_prefix(old_path)?;
            if new_path.starts_with(&old_prefix) {
                return Err(SessionError::FileInvalidPath);
            }
        }
        tsclient_rs::rename_file(
            client,
            channel_id,
            old_path,
            new_path,
            &tsclient_rs::FileRenameOptions {
                password: clean_password,
                target_channel_id: None,
                target_channel_password: None,
                timeout_ms: Some(10_000),
            },
        )
        .await
        .map_err(file_protocol_error)?;
        return Ok(BatchFileOperationView {
            succeeded: 1,
            failed: 0,
            cancelled: false,
            failed_paths: Vec::new(),
        });
    }

    let s3_opts = tsclient_rs::S3FileOptions {
        password: clean_password,
        timeout_ms: Some(15_000),
    };
    let entries = tsclient_rs::list_s3_files(client, channel_id, &s3_opts)
        .await
        .map_err(file_protocol_error)?;

    if !is_directory {
        let new_prefix = s3_directory_prefix(new_path)?;
        if entries
            .iter()
            .any(|entry| entry.path == new_path || entry.path.starts_with(&new_prefix))
        {
            return Err(SessionError::FileAlreadyExists);
        }
        tsclient_rs::rename_s3_file(client, channel_id, old_path, new_path, &s3_opts)
            .await
            .map_err(file_protocol_error)?;
        return Ok(BatchFileOperationView {
            succeeded: 1,
            failed: 0,
            cancelled: false,
            failed_paths: Vec::new(),
        });
    }

    let plan = plan_s3_directory_rename(&entries, old_path, new_path)?;
    let total = plan.len() as u64;
    let chunks = chunk_s3_renames(&plan, MAX_S3_BATCH_ITEMS, MAX_S3_BATCH_COMMAND_BYTES);
    let mut succeeded = 0u32;
    let mut failed = 0u32;
    let mut failed_paths = Vec::new();
    let mut processed = 0u64;

    for (index, chunk) in chunks.iter().enumerate() {
        if abort.is_some_and(tsclient_rs::AbortSignal::is_aborted) {
            return Ok(BatchFileOperationView {
                succeeded,
                failed,
                cancelled: true,
                failed_paths,
            });
        }
        if index > 0 {
            tokio::time::sleep(S3_BATCH_PACE).await;
            if abort.is_some_and(tsclient_rs::AbortSignal::is_aborted) {
                return Ok(BatchFileOperationView {
                    succeeded,
                    failed,
                    cancelled: true,
                    failed_paths,
                });
            }
        }
        let outcome = if chunk.len() == 1 {
            tsclient_rs::rename_s3_file(
                client,
                channel_id,
                &chunk[0].old_path,
                &chunk[0].new_path,
                &s3_opts,
            )
            .await
        } else {
            tsclient_rs::rename_s3_files(client, channel_id, chunk, &s3_opts).await
        };
        match outcome {
            Ok(()) => {
                succeeded = succeeded.saturating_add(chunk.len() as u32);
                processed = processed.saturating_add(chunk.len() as u64);
                on_progress(processed, total);
            }
            Err(err) if is_flood_error(&err) => {
                warn!(target: "session", operation = "rename", channel_id, code = 524, processed, total, error = %err, "rate limited; stopping batch early");
                for item in chunk {
                    failed = failed.saturating_add(1);
                    failed_paths.push(item.old_path.clone());
                }
                for rest in &chunks[index + 1..] {
                    for item in rest {
                        failed = failed.saturating_add(1);
                        failed_paths.push(item.old_path.clone());
                    }
                }
                break;
            }
            Err(err) => {
                // 批量失败时退回逐项执行，以精确收集非原子失败清单。
                warn!(target: "session", operation = "rename", channel_id, chunk_items = chunk.len(), code = ?err.server_error_code(), error = %err, "batch failed; retrying items one by one");
                for item in chunk {
                    if abort.is_some_and(tsclient_rs::AbortSignal::is_aborted) {
                        return Ok(BatchFileOperationView {
                            succeeded,
                            failed,
                            cancelled: true,
                            failed_paths,
                        });
                    }
                    match tsclient_rs::rename_s3_file(
                        client,
                        channel_id,
                        &item.old_path,
                        &item.new_path,
                        &s3_opts,
                    )
                    .await
                    {
                        Ok(()) => succeeded = succeeded.saturating_add(1),
                        Err(err) => {
                            debug!(target: "session", operation = "rename", channel_id, code = ?err.server_error_code(), error = %err, "item failed");
                            failed = failed.saturating_add(1);
                            failed_paths.push(item.old_path.clone());
                        }
                    }
                    processed = processed.saturating_add(1);
                    on_progress(processed, total);
                }
            }
        }
    }

    Ok(BatchFileOperationView {
        succeeded,
        failed,
        cancelled: false,
        failed_paths,
    })
}

#[allow(clippy::too_many_arguments)]
pub(crate) async fn delete_entry(
    client: &Client,
    channel_id: u64,
    path: &str,
    is_directory: bool,
    password: &str,
    abort: Option<&tsclient_rs::AbortSignal>,
    on_progress: impl FnMut(u64, u64),
) -> Result<BatchFileOperationView, SessionError> {
    let result = delete_entry_inner(
        client,
        channel_id,
        path,
        is_directory,
        password,
        abort,
        on_progress,
    )
    .await;
    log_batch_result("delete", channel_id, path, is_directory, &result);
    result
}

#[allow(clippy::too_many_arguments)]
async fn delete_entry_inner(
    client: &Client,
    channel_id: u64,
    path: &str,
    is_directory: bool,
    password: &str,
    abort: Option<&tsclient_rs::AbortSignal>,
    mut on_progress: impl FnMut(u64, u64),
) -> Result<BatchFileOperationView, SessionError> {
    remote_file_path(path)?;
    if channel_id == 0 {
        return Err(SessionError::NotInChannel);
    }
    let clean_password = (!password.is_empty()).then(|| password.to_string());

    if !client.server_capabilities().supports_s3() {
        tsclient_rs::delete_file(
            client,
            channel_id,
            &[path.to_string()],
            &tsclient_rs::FileOptions {
                password: clean_password,
                timeout_ms: Some(10_000),
            },
        )
        .await
        .map_err(file_protocol_error)?;
        return Ok(BatchFileOperationView {
            succeeded: 1,
            failed: 0,
            cancelled: false,
            failed_paths: Vec::new(),
        });
    }

    let s3_opts = tsclient_rs::S3FileOptions {
        password: clean_password,
        timeout_ms: Some(15_000),
    };
    if !is_directory {
        tsclient_rs::delete_s3_file(client, channel_id, &[path.to_string()], &s3_opts)
            .await
            .map_err(file_protocol_error)?;
        return Ok(BatchFileOperationView {
            succeeded: 1,
            failed: 0,
            cancelled: false,
            failed_paths: Vec::new(),
        });
    }

    let entries = tsclient_rs::list_s3_files(client, channel_id, &s3_opts)
        .await
        .map_err(file_protocol_error)?;
    let (paths, _) = plan_s3_directory_delete(&entries, path)?;
    if paths.is_empty() {
        return Err(SessionError::FileNotFound);
    }
    let total = paths.len() as u64;
    let chunks = chunk_s3_delete_paths(&paths, MAX_S3_BATCH_ITEMS, MAX_S3_BATCH_COMMAND_BYTES);
    let mut succeeded = 0u32;
    let mut failed = 0u32;
    let mut failed_paths = Vec::new();
    let mut processed = 0u64;

    for (index, chunk) in chunks.iter().enumerate() {
        if abort.is_some_and(tsclient_rs::AbortSignal::is_aborted) {
            return Ok(BatchFileOperationView {
                succeeded,
                failed,
                cancelled: true,
                failed_paths,
            });
        }
        if index > 0 {
            tokio::time::sleep(S3_BATCH_PACE).await;
            if abort.is_some_and(tsclient_rs::AbortSignal::is_aborted) {
                return Ok(BatchFileOperationView {
                    succeeded,
                    failed,
                    cancelled: true,
                    failed_paths,
                });
            }
        }
        match tsclient_rs::delete_s3_file(client, channel_id, chunk, &s3_opts).await {
            Ok(()) => {
                succeeded = succeeded.saturating_add(chunk.len() as u32);
                processed = processed.saturating_add(chunk.len() as u64);
                on_progress(processed, total);
            }
            Err(err) if is_flood_error(&err) => {
                warn!(target: "session", operation = "delete", channel_id, code = 524, processed, total, error = %err, "rate limited; stopping batch early");
                for item in chunk {
                    failed = failed.saturating_add(1);
                    failed_paths.push(item.clone());
                }
                for rest in &chunks[index + 1..] {
                    for item in rest {
                        failed = failed.saturating_add(1);
                        failed_paths.push(item.clone());
                    }
                }
                break;
            }
            Err(err) => {
                warn!(target: "session", operation = "delete", channel_id, chunk_items = chunk.len(), code = ?err.server_error_code(), error = %err, "batch failed; retrying items one by one");
                for item in chunk {
                    if abort.is_some_and(tsclient_rs::AbortSignal::is_aborted) {
                        return Ok(BatchFileOperationView {
                            succeeded,
                            failed,
                            cancelled: true,
                            failed_paths,
                        });
                    }
                    match tsclient_rs::delete_s3_file(
                        client,
                        channel_id,
                        std::slice::from_ref(item),
                        &s3_opts,
                    )
                    .await
                    {
                        Ok(()) => succeeded = succeeded.saturating_add(1),
                        Err(err) => {
                            debug!(target: "session", operation = "delete", channel_id, code = ?err.server_error_code(), error = %err, "item failed");
                            failed = failed.saturating_add(1);
                            failed_paths.push(item.clone());
                        }
                    }
                    processed = processed.saturating_add(1);
                    on_progress(processed, total);
                }
            }
        }
    }

    Ok(BatchFileOperationView {
        succeeded,
        failed,
        cancelled: false,
        failed_paths,
    })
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
    let result = files_inner(client, channel_id, path, password).await;
    if let Err(error) = &result {
        warn!(target: "session", operation = "list_files", channel_id, path, error = %error, "operation failed");
    }
    result
}

async fn files_inner(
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
        .map_err(file_protocol_error)?;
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
    .map_err(file_protocol_error)?;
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

    #[test]
    fn file_power_gating_fails_closed() {
        assert!(!file_power_permitted(None, None));
        assert!(!file_power_permitted(None, Some(0)));
        assert!(!file_power_permitted(Some(0), None));
        assert!(!file_power_permitted(Some(-1), Some(0)));
        assert!(!file_power_permitted(Some(25), Some(50)));
        assert!(file_power_permitted(Some(50), None));
        assert!(file_power_permitted(Some(50), Some(0)));
        assert!(file_power_permitted(Some(50), Some(50)));
        assert!(file_power_permitted(Some(75), Some(50)));
    }

    #[test]
    fn s3_prefix_boundary_prevents_sibling_matches_and_self_containment() {
        let entries = vec![
            tsclient_rs::S3FileEntry {
                path: "/docs/a.pdf".into(),
                size: 100,
                modified_at: None,
            },
            tsclient_rs::S3FileEntry {
                path: "/docs/sub/b.png".into(),
                size: 250,
                modified_at: None,
            },
            tsclient_rs::S3FileEntry {
                path: "/docs-old/keep.txt".into(),
                size: 500,
                modified_at: None,
            },
            tsclient_rs::S3FileEntry {
                path: "/docs2/keep2.txt".into(),
                size: 600,
                modified_at: None,
            },
        ];

        let (paths, summary) = plan_s3_directory_delete(&entries, "/docs").unwrap();
        assert_eq!(paths, vec!["/docs/a.pdf", "/docs/sub/b.png"]);
        assert_eq!(summary.file_count, 2);
        assert_eq!(summary.total_bytes, 350);
        assert!(summary.is_s3);

        // Self-containment must be rejected.
        assert!(matches!(
            plan_s3_directory_rename(&entries, "/docs", "/docs/nested"),
            Err(SessionError::FileInvalidPath)
        ));
        // Sibling target conflict must be rejected.
        assert!(matches!(
            plan_s3_directory_rename(&entries, "/docs", "/docs-old"),
            Err(SessionError::FileAlreadyExists)
        ));
        // Clean target succeeds and only moves exact prefix children.
        let plan = plan_s3_directory_rename(&entries, "/docs", "/archive").unwrap();
        assert_eq!(plan.len(), 2);
        assert_eq!(plan[0].old_path, "/docs/a.pdf");
        assert_eq!(plan[0].new_path, "/archive/a.pdf");
        assert_eq!(plan[1].old_path, "/docs/sub/b.png");
        assert_eq!(plan[1].new_path, "/archive/sub/b.png");
    }

    #[test]
    fn s3_batch_chunkers_respect_item_and_byte_limits() {
        let paths: Vec<String> = (0..45).map(|i| format!("/dir/file-{i:02}.bin")).collect();
        let chunks = chunk_s3_delete_paths(&paths, 20, 6 * 1024);
        assert_eq!(chunks.len(), 3);
        assert_eq!(chunks[0].len(), 20);
        assert_eq!(chunks[1].len(), 20);
        assert_eq!(chunks[2].len(), 5);

        let long_paths: Vec<String> = (0..6)
            .map(|i| format!("/dir/{}_{i}.bin", "a".repeat(200)))
            .collect();
        let byte_chunks = chunk_s3_delete_paths(&long_paths, 20, 600);
        assert!(byte_chunks.len() >= 3);
        for chunk in &byte_chunks {
            assert!(!chunk.is_empty());
        }

        let renames: Vec<tsclient_rs::S3FileRename> = (0..25)
            .map(|i| tsclient_rs::S3FileRename {
                old_path: format!("/old/f-{i}.txt"),
                new_path: format!("/new/f-{i}.txt"),
            })
            .collect();
        let rename_chunks = chunk_s3_renames(&renames, 10, 6 * 1024);
        assert_eq!(rename_chunks.len(), 3);
        assert_eq!(rename_chunks[0].len(), 10);
        assert_eq!(rename_chunks[1].len(), 10);
        assert_eq!(rename_chunks[2].len(), 5);
    }
}
