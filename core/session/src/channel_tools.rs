use std::{
    collections::{HashMap, HashSet},
    time::{Duration, Instant},
};

use tracing::{debug, info, warn};
use tsclient_rs::Client;

use crate::{ClientView, SessionError};

type Row = HashMap<String, String>;

/// Own power/limit permissions queried via `permget` to supply values omitted from
/// `notifyclientneededpermissions` and override stale passive entries after demotion.
const OWN_PERMISSION_NAMES: &[&str] = &[
    "i_group_member_add_power",
    "i_group_member_remove_power",
    "i_client_kick_from_channel_power",
    "i_client_kick_from_server_power",
    "i_client_max_avatar_filesize",
    "b_client_skip_channelgroup_permissions",
    "i_ft_file_browse_power",
    "i_ft_file_upload_power",
    "i_ft_file_download_power",
    "i_ft_directory_create_power",
    "i_ft_file_rename_power",
    "i_ft_file_delete_power",
];

/// Extra permission names needed only for ID resolution / decoding (not queried in `OWN_PERMISSION_NAMES`).
const EXTRA_USED_PERMISSION_NAMES: &[&str] = &[
    "i_client_needed_kick_from_channel_power",
    "i_client_needed_kick_from_server_power",
    "i_ft_needed_file_browse_power",
    "i_ft_needed_file_upload_power",
    "i_ft_needed_file_download_power",
    "i_ft_needed_directory_create_power",
    "i_ft_needed_file_rename_power",
    "i_ft_needed_file_delete_power",
];

fn all_used_permission_names() -> Vec<&'static str> {
    OWN_PERMISSION_NAMES
        .iter()
        .chain(EXTRA_USED_PERMISSION_NAMES.iter())
        .copied()
        .collect()
}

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

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct MemberGroupView {
    pub channel_id: u64,
    pub id: u64,
    pub name: String,
    pub kind: GroupKind,
    pub member: bool,
    pub can_add: bool,
    pub can_remove: bool,
    pub persistent: bool,
    pub inherited: bool,
    pub inherited_channel_id: Option<u64>,
    pub sort_id: i32,
    pub icon_id: u32,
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

#[derive(Debug, Clone)]
enum OwnPermissionsCache {
    Loaded(HashMap<String, i32>),
    Unavailable,
}

#[derive(Default)]
pub(crate) struct ChannelTools {
    permission_ids: Option<HashMap<String, u32>>,
    own_permissions: Option<OwnPermissionsCache>,
    passive_permissions: HashMap<u32, i32>,
    definitions: Option<(Instant, Vec<GroupDefinition>)>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) struct GroupDefinition {
    pub(crate) id: u64,
    pub(crate) name: String,
    pub(crate) kind: GroupKind,
    pub(crate) group_type: i32,
    pub(crate) needed_add: Option<i32>,
    pub(crate) needed_remove: Option<i32>,
    pub(crate) persistent: bool,
    pub(crate) sort_id: i32,
    pub(crate) icon_id: u32,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) struct MemberRecord {
    pub(crate) client_id: i32,
    pub(crate) database_id: u64,
    pub(crate) channel_id: u64,
    pub(crate) uid: String,
    pub(crate) server_groups: Vec<u64>,
    pub(crate) channel_group_id: Option<u64>,
    pub(crate) channel_group_inherited_channel_id: Option<u64>,
}

#[derive(Debug, Clone, Copy)]
pub(crate) struct MemberLookup<'a> {
    pub(crate) uid: &'a str,
    pub(crate) client_id: i32,
    pub(crate) directory_row: Option<&'a ClientView>,
    pub(crate) channel_group_cleared: bool,
}

#[derive(Debug, Clone, Copy)]
pub(crate) struct KickRequest<'a> {
    pub(crate) member: MemberLookup<'a>,
    pub(crate) channel_id: u64,
    pub(crate) target: KickTarget,
    pub(crate) reason: &'a str,
}

#[derive(Debug, Clone, Copy)]
pub(crate) struct MemberGroupChange<'a> {
    pub(crate) member: MemberLookup<'a>,
    pub(crate) group_id: u64,
    pub(crate) channel_id: u64,
    pub(crate) kind: GroupKind,
    pub(crate) enabled: bool,
}

pub(crate) fn protocol_error(error: tsclient_rs::Error) -> SessionError {
    protocol_error_with_ids(error, None)
}

pub(crate) fn protocol_error_with_ids(
    error: tsclient_rs::Error,
    permission_ids: Option<&HashMap<String, u32>>,
) -> SessionError {
    match error {
        tsclient_rs::Error::ServerError {
            code: 2568,
            failed_permission_id,
            failed_permission,
            ..
        } => {
            let permission = failed_permission.or_else(|| {
                let pid = failed_permission_id?;
                permission_ids?
                    .iter()
                    .find_map(|(name, &mapped)| (mapped == pid).then(|| name.clone()))
            });
            SessionError::PermissionDenied {
                permission,
                permission_id: failed_permission_id,
            }
        }
        tsclient_rs::Error::ServerError { code: 512, .. } => SessionError::MemberUnavailable,
        tsclient_rs::Error::ServerError { code: 781, .. } => SessionError::ChannelPasswordRequired,
        tsclient_rs::Error::ServerError { code: 1028, .. } => SessionError::ServerPasswordRequired,
        tsclient_rs::Error::ServerError { code: 3840, .. } => SessionError::PrivilegeKeyInvalid,
        tsclient_rs::Error::CommandTimeout { .. } => SessionError::Timeout,
        tsclient_rs::Error::NotConnected(_) => SessionError::NotConnected,
        error => SessionError::Protocol(error.to_string()),
    }
}

pub(crate) fn privilege_key_error(error: tsclient_rs::Error) -> SessionError {
    match error {
        tsclient_rs::Error::ServerError { code: 3840, .. } => SessionError::PrivilegeKeyInvalid,
        tsclient_rs::Error::ServerError { code: 2568, .. } => {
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

fn is_insufficient_permission(error: &SessionError) -> bool {
    match error {
        SessionError::PermissionDenied { .. } | SessionError::FilePermissionDenied => true,
        SessionError::Protocol(message) => {
            message.contains("(id=2568)") || message.contains("(code 2568)")
        }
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

pub(crate) fn parse_permission_list_rows(
    rows: &[Row],
) -> Result<HashMap<String, u32>, SessionError> {
    let mut ids = HashMap::new();
    for (index, row) in rows
        .iter()
        .filter(|row| row.contains_key("permname"))
        .enumerate()
    {
        let Some(name) = row.get("permname").filter(|name| !name.is_empty()) else {
            continue;
        };
        let id = match row
            .get("permid")
            .map(|raw| raw.trim())
            .filter(|raw| !raw.is_empty())
        {
            Some(raw) => {
                let parsed = raw
                    .parse::<u32>()
                    .map_err(|_| SessionError::Protocol("invalid permission id".into()))?;
                if parsed == 0 {
                    return Err(SessionError::Protocol("invalid permission id".into()));
                }
                parsed
            }
            None => u32::try_from(index + 1)
                .map_err(|_| SessionError::Protocol("too many permissions".into()))?,
        };
        ids.insert(name.clone(), id);
    }
    if ids.is_empty() {
        return Err(SessionError::Protocol("permission list unavailable".into()));
    }
    Ok(ids)
}

/// 合并 `permget` 权威值与 `notifyclientneededpermissions` 被动缓存：
/// - `permget` 不可用（例如 Guest 返回 `2568`）时回退被动缓存；
/// - `permget` 返回非零值时以 `permget` 为准（补齐 TS6 省略的踢人/文件权限并覆盖陈旧缓存）；
/// - `permget` 返回 `0` 时仅在被动缓存显式推送了 `Some(0)` 才保留 `Some(0)`，否则视为未授予/已撤权（`None`），
///   既避免未设权限以 `0` 误放行，又在降权后清除 `tsclient-rs` 残留的正值。
pub(crate) fn resolve_own_permission_value(
    permget_value: Option<i32>,
    passive_value: Option<i32>,
    permget_authoritative: bool,
) -> Option<i32> {
    if !permget_authoritative {
        return passive_value;
    }
    match permget_value {
        Some(0) => match passive_value {
            Some(0) => Some(0),
            _ => None,
        },
        Some(value) => Some(value),
        None => passive_value,
    }
}

fn parse_wire_icon_id(raw: Option<&str>) -> u32 {
    let Some(text) = raw.map(str::trim).filter(|v| !v.is_empty()) else {
        return 0;
    };
    if let Ok(val) = text.parse::<u32>() {
        return val;
    }
    if let Ok(val) = text.parse::<i32>()
        && val < 0
    {
        return val as u32;
    }
    if let Ok(val) = text.parse::<u64>()
        && val >= 0xFFFF_FFFF_8000_0000
    {
        return val as u32;
    }
    0
}

fn parse_optional_power(raw: Option<&str>) -> Option<i32> {
    let text = raw?.trim();
    if text.is_empty() {
        return None;
    }
    text.parse::<i32>().ok()
}

pub(crate) fn parse_raw_server_groups(rows: &[Row]) -> Vec<GroupDefinition> {
    parse_raw_groups(rows, "sgid", GroupKind::Server)
}

pub(crate) fn parse_raw_channel_groups(rows: &[Row]) -> Vec<GroupDefinition> {
    parse_raw_groups(rows, "cgid", GroupKind::Channel)
}

fn parse_raw_groups(rows: &[Row], id_key: &str, kind: GroupKind) -> Vec<GroupDefinition> {
    let mut definitions = Vec::new();
    let mut seen_ids = HashSet::new();
    for row in rows {
        let Some(id) = row
            .get(id_key)
            .and_then(|v| v.trim().parse::<u64>().ok())
            .filter(|&id| id != 0)
        else {
            continue;
        };
        if !seen_ids.insert(id) {
            continue;
        }
        definitions.push(GroupDefinition {
            id,
            name: row.get("name").cloned().unwrap_or_default(),
            kind,
            group_type: row
                .get("type")
                .and_then(|v| v.trim().parse::<i32>().ok())
                .unwrap_or(0),
            needed_add: parse_optional_power(row.get("n_member_addp").map(String::as_str)),
            needed_remove: parse_optional_power(row.get("n_member_removep").map(String::as_str)),
            persistent: row.get("savedb").is_some_and(|v| v.trim() == "1"),
            sort_id: row
                .get("sortid")
                .and_then(|v| v.trim().parse::<i32>().ok())
                .unwrap_or(0),
            icon_id: parse_wire_icon_id(row.get("iconid").map(String::as_str)),
        });
    }
    definitions
}

/// `tsclient-rs` 的 `ViewStore` 将缺失的 `n_member_addp`/`n_member_removep` 折叠为 `0`，
/// 因此回退读取 `ViewStore` 组定义时仅保留正权重，将 `0` 视作未知（`None`）以保持失败闭合。
fn view_store_power(power: i32) -> Option<i32> {
    (power > 0).then_some(power)
}

fn definitions_from_server_groups(
    server_groups: &[tsclient_rs::ServerGroup],
) -> Vec<GroupDefinition> {
    let mut seen = HashSet::new();
    server_groups
        .iter()
        .filter(|g| g.id != 0 && seen.insert(g.id))
        .map(|group| GroupDefinition {
            id: group.id,
            name: group.name.clone(),
            kind: GroupKind::Server,
            group_type: group.group_type,
            needed_add: view_store_power(group.member_add_power),
            needed_remove: view_store_power(group.member_remove_power),
            persistent: group.save_db,
            sort_id: group.sort_id,
            icon_id: group.icon_id.unwrap_or(0),
        })
        .collect()
}

fn definitions_from_channel_groups(
    channel_groups: &[tsclient_rs::ChannelGroup],
    default_channel_group: Option<u64>,
) -> Vec<GroupDefinition> {
    let mut seen = HashSet::new();
    channel_groups
        .iter()
        .filter(|g| g.id != 0 && seen.insert(g.id))
        .map(|group| {
            let needed_remove =
                if group.member_remove_power == 0 && default_channel_group == Some(group.id) {
                    Some(0)
                } else {
                    view_store_power(group.member_remove_power)
                };
            GroupDefinition {
                id: group.id,
                name: group.name.clone(),
                kind: GroupKind::Channel,
                group_type: group.group_type,
                needed_add: view_store_power(group.member_add_power),
                needed_remove,
                persistent: group.save_db,
                sort_id: group.sort_id,
                icon_id: group.icon_id.unwrap_or(0),
            }
        })
        .collect()
}

#[cfg(test)]
pub(crate) fn definitions_from_groups(
    server_groups: &[tsclient_rs::ServerGroup],
    channel_groups: &[tsclient_rs::ChannelGroup],
    default_channel_group: Option<u64>,
) -> Vec<GroupDefinition> {
    let mut definitions = definitions_from_server_groups(server_groups);
    definitions.extend(definitions_from_channel_groups(
        channel_groups,
        default_channel_group,
    ));
    sort_group_definitions(&mut definitions);
    definitions
}

pub(crate) fn sort_group_definitions(definitions: &mut [GroupDefinition]) {
    definitions.sort_by_key(|def| {
        let kind_rank = match def.kind {
            GroupKind::Server => 0u8,
            GroupKind::Channel => 1u8,
        };
        (kind_rank, def.sort_id == 0, def.sort_id, def.id)
    });
}

fn is_regular_group(definition: &GroupDefinition) -> bool {
    definition.group_type == tsclient_rs::GroupType::Regular as i32
}

pub(crate) fn is_toggleable_server_group(
    definition: &GroupDefinition,
    default_server_group: Option<u64>,
) -> bool {
    match default_server_group {
        Some(default_id) => definition.id != default_id,
        None => definition.persistent,
    }
}

impl ChannelTools {
    /// 权限变更或切频道时清除组定义与主动 `permget` 缓存（保留连接期内稳定的 `permission_ids`）。
    pub(crate) fn reset_permissions(&mut self) {
        self.definitions = None;
        self.own_permissions = None;
        if self.permission_ids.as_ref().is_some_and(HashMap::is_empty) {
            self.permission_ids = None;
        }
    }

    /// 视图更新时仅清除 30 秒组定义缓存，不清空 `permission_ids` 或 `own_permissions`。
    pub(crate) fn reset_definitions(&mut self) {
        self.definitions = None;
    }

    /// 吸收 `notifyclientneededpermissions` 推送的一条自身权限更新；仅在净值变化时返回 `true`。
    pub(crate) fn apply_own_permission_notification(&mut self, params: &Row) -> bool {
        let Some(raw_id) = params.get("permid").map(String::as_str) else {
            return false;
        };
        if raw_id.is_empty() || !raw_id.bytes().all(|b| b.is_ascii_digit()) {
            return false;
        }
        let Ok(permid) = raw_id.parse::<u32>() else {
            return false;
        };
        if permid == 0 {
            return false;
        }
        match params.get("permvalue").map(String::as_str) {
            None | Some("") => self.passive_permissions.remove(&permid).is_some(),
            Some(raw_val) => {
                let digits = raw_val.strip_prefix('-').unwrap_or(raw_val);
                if digits.is_empty() || !digits.bytes().all(|b| b.is_ascii_digit()) {
                    return false;
                }
                let Ok(value) = raw_val.parse::<i32>() else {
                    return false;
                };
                self.passive_permissions.insert(permid, value) != Some(value)
            }
        }
    }

    #[cfg(test)]
    pub(crate) fn has_cached_definitions(&self) -> bool {
        self.definitions.is_some()
    }

    #[cfg(test)]
    pub(crate) fn has_cached_own_permissions(&self) -> bool {
        self.own_permissions.is_some()
    }

    #[cfg(test)]
    pub(crate) fn has_cached_permission_ids(&self) -> bool {
        self.permission_ids.is_some()
    }

    async fn ensure_permission_ids(
        &mut self,
        client: &Client,
    ) -> Result<&HashMap<String, u32>, SessionError> {
        if self.permission_ids.is_none() {
            let mut last_error: Option<SessionError> = None;

            // Tier 1: `permissionlist` (supports TS6 omitted `permid` via 1-based index).
            let list_opts = tsclient_rs::CommandOptions {
                timeout_ms: Some(15_000),
                ..Default::default()
            };
            match client
                .exec_with_options("permissionlist", Some(list_opts))
                .await
            {
                Ok(rows) => match parse_permission_list_rows(&rows) {
                    Ok(ids) => {
                        self.permission_ids = Some(ids);
                    }
                    Err(err) => {
                        log_degraded("permissionlist.parse", &err);
                        last_error = Some(err);
                    }
                },
                Err(tsclient_rs::Error::NotConnected(_)) => return Err(SessionError::NotConnected),
                Err(err) => {
                    let mapped = protocol_error(err);
                    log_degraded("permissionlist", &mapped);
                    last_error = Some(mapped);
                }
            }

            // Tier 2: `permidgetbyname` fallback for all used permission names.
            let all_names = all_used_permission_names();
            if self.permission_ids.is_none() {
                let rows: Vec<Vec<(String, tsclient_rs::ParamValue)>> = all_names
                    .iter()
                    .map(|name| vec![("permsid".to_string(), (*name).into())])
                    .collect();
                let req =
                    tsclient_rs::CommandRequest::named(tsclient_rs::CommandName::PermIDGetByName)
                        .with_rows(rows);
                match client.send(req, None).await {
                    Ok(entries) => {
                        let ids: HashMap<String, u32> = entries
                            .into_iter()
                            .filter_map(|row| {
                                let name = row.get("permsid").filter(|s| !s.is_empty())?.clone();
                                let id = row.get("permid")?.parse::<u32>().ok()?;
                                (id > 0).then_some((name, id))
                            })
                            .collect();
                        if !ids.is_empty() {
                            self.permission_ids = Some(ids);
                        }
                    }
                    Err(tsclient_rs::Error::NotConnected(_)) => {
                        return Err(SessionError::NotConnected);
                    }
                    Err(err) => {
                        let mapped = protocol_error(err);
                        log_degraded("permidgetbyname", &mapped);
                        last_error = Some(mapped);
                    }
                }
            }

            // Tier 3: `permget` fallback by `permsid` (also seeds `own_permissions`).
            // Even when returned rows omit `permid` (`id == 0`), keep the loaded `own_permissions`
            // and install an empty `permission_ids` map so all callers resolve via `permsid`.
            if self.permission_ids.is_none() {
                let keys: Vec<tsclient_rs::PermissionKey> = all_names
                    .iter()
                    .map(|name| tsclient_rs::PermissionKey::Name((*name).to_string()))
                    .collect();
                match tsclient_rs::get_own_permissions(client, &keys, None).await {
                    Ok(entries) => {
                        let mut ids = HashMap::new();
                        let mut own = HashMap::new();
                        for entry in entries {
                            if !entry.name.is_empty() {
                                if entry.id > 0 {
                                    ids.insert(entry.name.clone(), entry.id);
                                }
                                own.insert(entry.name, clamp_perm_i32(entry.value));
                            }
                        }
                        if !own.is_empty() {
                            if self.own_permissions.is_none() {
                                self.own_permissions = Some(OwnPermissionsCache::Loaded(own));
                            }
                            self.permission_ids = Some(ids);
                        } else if !ids.is_empty() {
                            self.permission_ids = Some(ids);
                        }
                    }
                    Err(tsclient_rs::Error::NotConnected(_)) => {
                        return Err(SessionError::NotConnected);
                    }
                    Err(err) => {
                        let mapped = protocol_error(err);
                        log_degraded("permget.ids_fallback", &mapped);
                        if matches!(mapped, SessionError::PermissionDenied { .. }) {
                            self.own_permissions = Some(OwnPermissionsCache::Unavailable);
                        }
                        last_error = Some(mapped);
                    }
                }
            }

            if self.permission_ids.is_none() {
                return Err(last_error.unwrap_or_else(|| {
                    SessionError::Protocol("permission list unavailable".into())
                }));
            }
        }
        self.permission_ids
            .as_ref()
            .ok_or_else(|| SessionError::Protocol("permission list unavailable".into()))
    }

    async fn ensure_own_permissions(&mut self, client: &Client) {
        if self.own_permissions.is_some() {
            return;
        }
        let keys: Vec<tsclient_rs::PermissionKey> = OWN_PERMISSION_NAMES
            .iter()
            .map(|name| tsclient_rs::PermissionKey::Name((*name).to_string()))
            .collect();
        match tsclient_rs::get_own_permissions(client, &keys, None).await {
            Ok(entries) => {
                let mut map = HashMap::with_capacity(entries.len());
                for entry in entries {
                    if !entry.name.is_empty() {
                        map.insert(entry.name, clamp_perm_i32(entry.value));
                    }
                }
                self.own_permissions = Some(OwnPermissionsCache::Loaded(map));
            }
            Err(err) => {
                let mapped = protocol_error_with_ids(err, self.permission_ids.as_ref());
                if is_insufficient_permission(&mapped) {
                    debug!(
                        target: "session",
                        operation = "permget",
                        error = %mapped,
                        "own permissions query unavailable: insufficient permission; using passive cache"
                    );
                    self.own_permissions = Some(OwnPermissionsCache::Unavailable);
                } else {
                    warn!(
                        target: "session",
                        operation = "permget",
                        error = %mapped,
                        "own permissions query failed; falling back to passive cache"
                    );
                }
            }
        }
    }

    fn resolve_own_permission_cached(&self, _client: &Client, name: &str) -> Option<i32> {
        let passive = self
            .permission_ids
            .as_ref()
            .and_then(|ids| ids.get(name))
            .and_then(|id| self.passive_permissions.get(id).copied());
        match &self.own_permissions {
            Some(OwnPermissionsCache::Loaded(map)) => {
                resolve_own_permission_value(map.get(name).copied(), passive, true)
            }
            Some(OwnPermissionsCache::Unavailable) | None => {
                resolve_own_permission_value(None, passive, false)
            }
        }
    }

    async fn resolve_own_permission(
        &mut self,
        client: &Client,
        name: &str,
    ) -> Result<Option<i32>, SessionError> {
        self.ensure_permission_ids(client).await?;
        self.ensure_own_permissions(client).await;
        Ok(self.resolve_own_permission_cached(client, name))
    }

    async fn fetch_group_definitions(
        &self,
        client: &Client,
        command: &'static str,
        group_kind: &'static str,
        parse_raw: fn(&[Row]) -> Vec<GroupDefinition>,
        fallback_view: impl FnOnce() -> (Vec<GroupDefinition>, bool),
    ) -> Result<(Vec<GroupDefinition>, bool), SessionError> {
        let opts = tsclient_rs::CommandOptions {
            timeout_ms: Some(15_000),
            ..Default::default()
        };
        match client.exec_with_options(command, Some(opts)).await {
            Ok(rows) => Ok((parse_raw(&rows), true)),
            Err(err) if err.is_server_error_code(tsclient_rs::ErrorCode::DatabaseEmptyResult) => {
                Ok((Vec::new(), true))
            }
            Err(err)
                if err.is_server_error_code(
                    tsclient_rs::ErrorCode::PermissionsClientInsufficient,
                ) =>
            {
                debug!(
                    target: "session",
                    group_kind,
                    code = 2568,
                    "raw group list unavailable: insufficient permission; checking view store"
                );
                Ok(fallback_view())
            }
            Err(err) => Err(protocol_error_with_ids(err, self.permission_ids.as_ref())),
        }
    }

    async fn ensure_definitions(
        &mut self,
        client: &Client,
    ) -> Result<Vec<GroupDefinition>, SessionError> {
        if let Some((loaded, defs)) = &self.definitions
            && loaded.elapsed() < Duration::from_secs(30)
        {
            return Ok(defs.clone());
        }

        let view = client.view();
        let default_channel_group = view.server().default_channel_group;
        let (server_defs, server_cacheable) = self
            .fetch_group_definitions(
                client,
                "servergrouplist",
                "server",
                parse_raw_server_groups,
                || {
                    let view_groups = view.server_groups();
                    if view.groups_loaded() || !view_groups.is_empty() {
                        let cacheable = !view_groups.is_empty();
                        (definitions_from_server_groups(&view_groups), cacheable)
                    } else {
                        (Vec::new(), false)
                    }
                },
            )
            .await?;

        let (channel_defs, channel_cacheable) = self
            .fetch_group_definitions(
                client,
                "channelgrouplist",
                "channel",
                parse_raw_channel_groups,
                || {
                    let view_groups = view.channel_groups();
                    if view.groups_loaded() || !view_groups.is_empty() {
                        let cacheable = !view_groups.is_empty();
                        (
                            definitions_from_channel_groups(&view_groups, default_channel_group),
                            cacheable,
                        )
                    } else {
                        (Vec::new(), false)
                    }
                },
            )
            .await?;

        let mut definitions = Vec::with_capacity(server_defs.len() + channel_defs.len());
        definitions.extend(server_defs);
        definitions.extend(channel_defs);
        sort_group_definitions(&mut definitions);

        if server_cacheable && channel_cacheable {
            self.definitions = Some((Instant::now(), definitions.clone()));
            Ok(definitions)
        } else {
            self.definitions = None;
            Ok(definitions)
        }
    }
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
    tools.ensure_permission_ids(client).await?;
    tools.ensure_own_permissions(client).await;
    Ok(AccessPowers {
        member_add: tools.resolve_own_permission_cached(client, "i_group_member_add_power"),
        member_remove: tools.resolve_own_permission_cached(client, "i_group_member_remove_power"),
        kick_channel: tools
            .resolve_own_permission_cached(client, "i_client_kick_from_channel_power"),
        kick_server: tools.resolve_own_permission_cached(client, "i_client_kick_from_server_power"),
    })
}

pub(crate) fn kick_power_permitted(power: Option<i32>) -> bool {
    power.is_some_and(|power| power > 0)
}

pub(crate) fn kick_permitted(power: Option<i32>, target_needed: Option<i32>) -> bool {
    match (power, target_needed) {
        (Some(p), Some(n)) => p > 0 && p >= n,
        (Some(p), None) => p > 0,
        (None, _) => false,
    }
}

pub(crate) fn permitted(power: Option<i32>, needed: Option<i32>) -> bool {
    matches!((power, needed), (Some(power), Some(needed)) if power >= needed)
}

fn channel_group_removable(member_remove_power: Option<i32>, group: &GroupDefinition) -> bool {
    match group.needed_remove {
        Some(needed) => member_remove_power.unwrap_or(0) >= needed,
        None => false,
    }
}

pub(crate) fn can_manage_any_group(
    member_add_power: Option<i32>,
    member_remove_power: Option<i32>,
    definitions: &[GroupDefinition],
    default_server_group: Option<u64>,
    default_channel_group: Option<u64>,
) -> bool {
    let server_manageable = definitions.iter().any(|definition| {
        definition.kind == GroupKind::Server
            && is_regular_group(definition)
            && is_toggleable_server_group(definition, default_server_group)
            && (permitted(member_add_power, definition.needed_add)
                || permitted(member_remove_power, definition.needed_remove))
    });
    if server_manageable {
        return true;
    }

    let addable_channel_groups: Vec<&GroupDefinition> = definitions
        .iter()
        .filter(|definition| {
            definition.kind == GroupKind::Channel
                && is_regular_group(definition)
                && permitted(member_add_power, definition.needed_add)
        })
        .collect();
    if addable_channel_groups.is_empty() {
        return false;
    }
    let removable_channel_groups: Vec<&GroupDefinition> = definitions
        .iter()
        .filter(|definition| {
            definition.kind == GroupKind::Channel
                && channel_group_removable(member_remove_power, definition)
        })
        .collect();
    addable_channel_groups.iter().any(|add_g| {
        removable_channel_groups
            .iter()
            .any(|rem_g| add_g.id != rem_g.id || default_channel_group != Some(add_g.id))
    })
}

pub(crate) async fn access(
    client: &Client,
    tools: &mut ChannelTools,
) -> Result<AccessView, SessionError> {
    let result = access_inner(client, tools).await;
    if let Err(error) = &result {
        warn!(
            target: "session",
            operation = "access",
            code = crate::actor::command_error_code(error),
            error = %error,
            "operation failed"
        );
    }
    result
}

async fn access_inner(
    client: &Client,
    tools: &mut ChannelTools,
) -> Result<AccessView, SessionError> {
    let powers = match access_powers(client, tools).await {
        Ok(powers) => powers,
        Err(error @ SessionError::PermissionDenied { .. }) => {
            log_degraded("access.permission_ids", &error);
            return Ok(AccessView::default());
        }
        Err(error) => return Err(error),
    };
    let can_kick_channel = kick_power_permitted(powers.kick_channel);
    let can_kick_server = kick_power_permitted(powers.kick_server);
    let has_any_group_power = powers.member_add.is_some() || powers.member_remove.is_some();
    let can_manage_members = if has_any_group_power {
        let server = client.view().server();
        match tools.ensure_definitions(client).await {
            Ok(definitions) => can_manage_any_group(
                powers.member_add,
                powers.member_remove,
                &definitions,
                server.default_server_group,
                server.default_channel_group,
            ),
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
    match tools
        .resolve_own_permission(client, "i_client_max_avatar_filesize")
        .await
    {
        Ok(value) => value,
        Err(error) => {
            log_degraded("avatar_size_limit", &error);
            None
        }
    }
}

/// 文件传输权限对比：
/// - `needed == Some(n)`（频道需求可读，缺省为 `Some(0)`）：`power >= n`（未授予 `None` 失败闭合）；
/// - `needed == None`（频道需求因 `2568` 不可读）：要求正权重 `power > 0`，由服务端最终兜底频道覆盖。
pub(crate) fn file_power_permitted(power: Option<i32>, needed: Option<i32>) -> bool {
    match (power, needed) {
        (Some(p), Some(n)) => p >= n,
        (Some(p), None) => p > 0,
        (None, _) => false,
    }
}

#[derive(Debug, Clone, Copy, Default, PartialEq, Eq)]
pub(crate) struct FilePowers {
    pub(crate) browse: Option<i32>,
    pub(crate) upload: Option<i32>,
    pub(crate) download: Option<i32>,
    pub(crate) create_directory: Option<i32>,
    pub(crate) rename: Option<i32>,
    pub(crate) delete: Option<i32>,
}

impl FilePowers {
    fn from_perm_map(perms: &HashMap<String, i32>) -> Self {
        Self {
            browse: perms.get("i_ft_file_browse_power").copied(),
            upload: perms.get("i_ft_file_upload_power").copied(),
            download: perms.get("i_ft_file_download_power").copied(),
            create_directory: perms.get("i_ft_directory_create_power").copied(),
            rename: perms.get("i_ft_file_rename_power").copied(),
            delete: perms.get("i_ft_file_delete_power").copied(),
        }
    }

    fn overlay_over(self, baseline: Self) -> Self {
        Self {
            browse: self.browse.or(baseline.browse),
            upload: self.upload.or(baseline.upload),
            download: self.download.or(baseline.download),
            create_directory: self.create_directory.or(baseline.create_directory),
            rename: self.rename.or(baseline.rename),
            delete: self.delete.or(baseline.delete),
        }
    }

    fn mutations_fail_closed(self) -> Self {
        Self {
            browse: self.browse,
            upload: None,
            download: self.download,
            create_directory: None,
            rename: None,
            delete: None,
        }
    }
}

/// 沿目标频道到根频道链查找成员在目标频道生效的频道组 ID（缺失时落到服务器默认频道组）。
pub(crate) fn resolve_effective_channel_group(
    channel_chain_leaf_to_root: &[u64],
    memberships: &[tsclient_rs::ChannelGroupMembership],
    default_channel_group: Option<u64>,
) -> Option<u64> {
    for &cid in channel_chain_leaf_to_root {
        if let Some(found) = memberships
            .iter()
            .find(|entry| entry.channel_id == cid && entry.group_id != 0)
        {
            return Some(found.group_id);
        }
    }
    default_channel_group
}

fn clamp_perm_i32(value: i64) -> i32 {
    i32::try_from(value).unwrap_or(if value < 0 { i32::MIN } else { i32::MAX })
}

fn collect_permission_entries(
    entries: Vec<tsclient_rs::PermissionEntry>,
    ids: &HashMap<String, u32>,
) -> HashMap<String, i32> {
    let id_to_name: HashMap<u32, &str> =
        ids.iter().map(|(name, id)| (*id, name.as_str())).collect();
    let mut map = HashMap::new();
    for entry in entries {
        let value = clamp_perm_i32(entry.value);
        match entry.permission {
            tsclient_rs::PermissionKey::Name(name) => {
                map.insert(name, value);
            }
            tsclient_rs::PermissionKey::Id(id) => {
                if let Some(name) = id_to_name.get(&id) {
                    map.insert((*name).to_string(), value);
                }
            }
        }
    }
    map
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum CrossChannelGroupResolution {
    SameAsSelf,
    DifferentGroup {
        target_group_perms: Option<FilePowers>,
    },
    Unknown,
}

pub(crate) fn resolve_cross_channel_file_powers(
    own_powers: FilePowers,
    skip_channelgroup_permissions: bool,
    self_cgid: Option<u64>,
    default_channel_group: Option<u64>,
    resolution: CrossChannelGroupResolution,
) -> FilePowers {
    if skip_channelgroup_permissions {
        return own_powers;
    }
    let self_is_default_cg = self_cgid.is_none() || self_cgid == default_channel_group;
    match resolution {
        CrossChannelGroupResolution::SameAsSelf => own_powers,
        CrossChannelGroupResolution::DifferentGroup { target_group_perms } => {
            if self_is_default_cg {
                match target_group_perms {
                    Some(target_perms) => target_perms.overlay_over(own_powers),
                    None => own_powers,
                }
            } else {
                match target_group_perms {
                    Some(target_perms) => target_perms,
                    None => own_powers.mutations_fail_closed(),
                }
            }
        }
        CrossChannelGroupResolution::Unknown => {
            if self_is_default_cg {
                own_powers
            } else {
                own_powers.mutations_fail_closed()
            }
        }
    }
}

/// 解析自身在 `effective_self_channel` 下的有效频道组 ID；
/// 若刚跨频道移动清空了频道组或 `ViewStore` 仍停留在旧频道，绝不回退读取陈旧的 `self_view.channel_group_id`。
pub(crate) fn resolve_self_channel_group_id(
    self_directory_row: Option<&ClientView>,
    self_view: Option<&tsclient_rs::ClientInfo>,
    effective_self_channel: u64,
    self_channel_group_cleared: bool,
) -> Option<u64> {
    if self_channel_group_cleared {
        return None;
    }
    self_directory_row
        .filter(|row| {
            effective_self_channel == 0
                || row.channel_id == 0
                || row.channel_id == effective_self_channel
        })
        .and_then(|row| row.channel_group_id)
        .filter(|&id| id != 0)
        .or_else(|| {
            self_view
                .filter(|view| {
                    effective_self_channel == 0
                        || view.channel_id == 0
                        || view.channel_id == effective_self_channel
                })
                .and_then(|view| view.channel_group_id)
                .filter(|&id| id != 0)
        })
}

/// 查询当前用户在指定频道下的文件操作能力与服务端特性（如 S3 不支持创建空目录）。
pub(crate) async fn channel_file_access(
    client: &Client,
    tools: &mut ChannelTools,
    channel_id: u64,
    self_channel_id: u64,
    self_directory_row: Option<&ClientView>,
    self_channel_group_cleared: bool,
) -> Result<ChannelFileAccessView, SessionError> {
    let supports_create_directory = !client.server_capabilities().supports_s3();
    let ids = match tools.ensure_permission_ids(client).await {
        Ok(ids) => ids.clone(),
        Err(error) => {
            log_degraded("channel_file_access", &error);
            return Ok(ChannelFileAccessView {
                supports_create_directory,
                ..ChannelFileAccessView::default()
            });
        }
    };
    tools.ensure_own_permissions(client).await;

    let own_powers = FilePowers {
        browse: tools.resolve_own_permission_cached(client, "i_ft_file_browse_power"),
        upload: tools.resolve_own_permission_cached(client, "i_ft_file_upload_power"),
        download: tools.resolve_own_permission_cached(client, "i_ft_file_download_power"),
        create_directory: tools
            .resolve_own_permission_cached(client, "i_ft_directory_create_power"),
        rename: tools.resolve_own_permission_cached(client, "i_ft_file_rename_power"),
        delete: tools.resolve_own_permission_cached(client, "i_ft_file_delete_power"),
    };
    let skip_channelgroup_permissions = tools
        .resolve_own_permission_cached(client, "b_client_skip_channelgroup_permissions")
        .is_some_and(|v| v > 0);

    let effective_self_channel = if self_channel_id != 0 {
        self_channel_id
    } else {
        client.channel_id()
    };

    let effective_powers = if channel_id == 0
        || effective_self_channel == 0
        || channel_id == effective_self_channel
    {
        own_powers
    } else {
        let view = client.view();
        let self_view = view.self_client();
        let self_dbid = self_view.as_ref().map(|c| c.database_id).unwrap_or(0);
        let self_cgid = resolve_self_channel_group_id(
            self_directory_row,
            self_view.as_ref(),
            effective_self_channel,
            self_channel_group_cleared,
        );
        let default_channel_group = view.server().default_channel_group;

        let resolution = if skip_channelgroup_permissions {
            CrossChannelGroupResolution::SameAsSelf
        } else if self_dbid > 0 {
            match tsclient_rs::list_channel_group_clients(
                client,
                tsclient_rs::ChannelGroupClientListOptions {
                    channel_id: None,
                    database_id: Some(self_dbid),
                    group_id: None,
                },
                None,
            )
            .await
            {
                Ok(memberships) => {
                    let mut chain: Vec<u64> = view
                        .path(channel_id)
                        .into_iter()
                        .rev()
                        .map(|ch| ch.id)
                        .collect();
                    if chain.is_empty() {
                        chain.push(channel_id);
                    }
                    let target_cgid = resolve_effective_channel_group(
                        &chain,
                        &memberships,
                        default_channel_group,
                    );
                    if target_cgid == self_cgid {
                        CrossChannelGroupResolution::SameAsSelf
                    } else {
                        let target_group_perms = match target_cgid {
                            Some(cgid) => {
                                match tsclient_rs::list_channel_group_permissions(
                                    client, cgid, None,
                                )
                                .await
                                {
                                    Ok(entries) => {
                                        let map = collect_permission_entries(entries, &ids);
                                        Some(FilePowers::from_perm_map(&map))
                                    }
                                    Err(err) => {
                                        let mapped = protocol_error_with_ids(err, Some(&ids));
                                        log_degraded(
                                            "channel_file_access.channelgrouppermlist",
                                            &mapped,
                                        );
                                        None
                                    }
                                }
                            }
                            None => None,
                        };
                        CrossChannelGroupResolution::DifferentGroup { target_group_perms }
                    }
                }
                Err(err) => {
                    let mapped = protocol_error_with_ids(err, Some(&ids));
                    log_degraded("channel_file_access.channelgroupclientlist", &mapped);
                    CrossChannelGroupResolution::Unknown
                }
            }
        } else {
            debug!(
                target: "session",
                channel_id,
                self_channel_id = effective_self_channel,
                "cross-channel file access check without self database id; using conservative baseline"
            );
            CrossChannelGroupResolution::Unknown
        };

        if !skip_channelgroup_permissions
            && !matches!(resolution, CrossChannelGroupResolution::SameAsSelf)
        {
            debug!(
                target: "session",
                channel_id,
                self_channel_id = effective_self_channel,
                self_cgid,
                default_channel_group,
                resolution = ?resolution,
                "cross-channel file access adjusted for channel group difference"
            );
        }
        resolve_cross_channel_file_powers(
            own_powers,
            skip_channelgroup_permissions,
            self_cgid,
            default_channel_group,
            resolution,
        )
    };

    let (channel_needed, channel_needed_readable) = if channel_id == 0 {
        (HashMap::new(), false)
    } else {
        match tsclient_rs::list_channel_permissions(client, channel_id, None).await {
            Ok(entries) => (collect_permission_entries(entries, &ids), true),
            Err(error) => {
                if error.server_error_code() == Some(2568) {
                    debug!(
                        target: "session",
                        channel_id,
                        code = 2568,
                        "channel permission list unavailable: insufficient permission; gating on positive own file power"
                    );
                } else {
                    warn!(
                        target: "session",
                        channel_id,
                        code = ?error.server_error_code(),
                        error = %error,
                        "channel permission list failed; gating on positive own file power"
                    );
                }
                (HashMap::new(), false)
            }
        }
    };

    // Never substitute `own("i_ft_needed_*")` for the target channel's `i_ft_needed_*`.
    let needed = |name: &str| {
        if channel_needed_readable {
            Some(channel_needed.get(name).copied().unwrap_or(0))
        } else {
            None
        }
    };

    let can_browse = file_power_permitted(
        effective_powers.browse,
        needed("i_ft_needed_file_browse_power"),
    );
    let can_upload = file_power_permitted(
        effective_powers.upload,
        needed("i_ft_needed_file_upload_power"),
    );
    let can_download = file_power_permitted(
        effective_powers.download,
        needed("i_ft_needed_file_download_power"),
    );
    let can_create_directory = supports_create_directory
        && file_power_permitted(
            effective_powers.create_directory,
            needed("i_ft_needed_directory_create_power"),
        );
    let can_rename = file_power_permitted(
        effective_powers.rename,
        needed("i_ft_needed_file_rename_power"),
    );
    let can_delete = file_power_permitted(
        effective_powers.delete,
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

pub(crate) fn merge_member_record(
    view_peer: Option<&tsclient_rs::ClientInfo>,
    directory_row: Option<&ClientView>,
    channel_group_cleared: bool,
    uid: &str,
    client_id: i32,
) -> Result<MemberRecord, SessionError> {
    if client_id <= 0 || uid.is_empty() {
        return Err(SessionError::MemberUnavailable);
    }

    let valid_view = match view_peer {
        Some(peer) if peer.id == client_id => match peer.uid.as_deref() {
            Some(peer_uid) if !peer_uid.is_empty() && peer_uid != uid => {
                return Err(SessionError::MemberUnavailable);
            }
            _ => Some(peer),
        },
        _ => None,
    };

    let valid_dir = match directory_row {
        Some(row) if row.id == client_id => {
            if !row.uid.is_empty() && row.uid != uid {
                return Err(SessionError::MemberUnavailable);
            }
            Some(row)
        }
        _ => None,
    };

    let uid_confirmed = valid_view
        .and_then(|peer| peer.uid.as_deref())
        .is_some_and(|peer_uid| peer_uid == uid)
        || valid_dir.is_some_and(|row| row.uid == uid);
    if !uid_confirmed {
        return Err(SessionError::MemberUnavailable);
    }

    let channel_id = valid_dir
        .map(|row| row.channel_id)
        .filter(|&cid| cid != 0)
        .or_else(|| {
            valid_view
                .map(|peer| peer.channel_id)
                .filter(|&cid| cid != 0)
        })
        .unwrap_or(0);
    let database_id = valid_view.map(|peer| peer.database_id).unwrap_or(0);
    let server_groups = match valid_dir {
        Some(row) => row.server_groups.clone(),
        None => valid_view
            .and_then(|peer| peer.server_groups.clone())
            .unwrap_or_default(),
    };

    let view_same_channel = valid_view.is_some_and(|peer| {
        channel_id == 0 || peer.channel_id == 0 || peer.channel_id == channel_id
    });
    let (channel_group_id, channel_group_inherited_channel_id) = match valid_dir {
        Some(row) => {
            if channel_group_cleared {
                (None, None)
            } else if let Some(cgid) = row.channel_group_id.filter(|&id| id != 0) {
                // `DirectoryState` holds the authoritative paired `(cgid, inherited_channel_id)`;
                // `None` means direct/pinned, never overwrite it with stale `ViewStore`.
                (
                    Some(cgid),
                    row.channel_group_inherited_channel_id
                        .filter(|&cid| cid != 0),
                )
            } else if view_same_channel {
                match valid_view
                    .and_then(|peer| peer.channel_group_id)
                    .filter(|&id| id != 0)
                {
                    Some(cgid) => (
                        Some(cgid),
                        valid_view
                            .and_then(|peer| peer.channel_group_inherited_channel_id)
                            .filter(|&cid| cid != 0),
                    ),
                    None => (None, None),
                }
            } else {
                (None, None)
            }
        }
        None => match valid_view
            .and_then(|peer| peer.channel_group_id)
            .filter(|&id| id != 0)
        {
            Some(cgid) => (
                Some(cgid),
                valid_view
                    .and_then(|peer| peer.channel_group_inherited_channel_id)
                    .filter(|&cid| cid != 0),
            ),
            None => (None, None),
        },
    };

    Ok(MemberRecord {
        client_id,
        database_id,
        channel_id,
        uid: uid.to_string(),
        server_groups,
        channel_group_id,
        channel_group_inherited_channel_id,
    })
}

pub(crate) fn apply_client_info_fallback(
    record: &mut MemberRecord,
    info: &Row,
    uid: &str,
    channel_group_cleared: bool,
) -> Result<(), SessionError> {
    if let Some(info_uid) = info
        .get("client_unique_identifier")
        .filter(|value| !value.is_empty())
        && info_uid != uid
    {
        return Err(SessionError::MemberUnavailable);
    }
    if record.database_id == 0
        && let Some(dbid) = info
            .get("client_database_id")
            .and_then(|v| v.parse::<u64>().ok())
            .filter(|&id| id != 0)
    {
        record.database_id = dbid;
    }
    let info_cid = info
        .get("cid")
        .or_else(|| info.get("client_channel_id"))
        .and_then(|v| v.parse::<u64>().ok())
        .filter(|&id| id != 0);
    let had_channel = record.channel_id != 0;
    if !had_channel && let Some(cid) = info_cid {
        record.channel_id = cid;
    }
    if record.server_groups.is_empty()
        && let Some(raw_groups) = info.get("client_servergroups")
    {
        record.server_groups = raw_groups
            .split(',')
            .filter_map(|token| token.trim().parse::<u64>().ok())
            .filter(|&id| id != 0)
            .collect();
    }
    let same_channel = !had_channel || info_cid == Some(record.channel_id);
    if !channel_group_cleared && same_channel && record.channel_group_id.is_none() {
        let cgid = info
            .get("client_channel_group_id")
            .and_then(|v| v.parse::<u64>().ok())
            .filter(|&id| id != 0);
        if let Some(cgid) = cgid {
            record.channel_group_id = Some(cgid);
            record.channel_group_inherited_channel_id = info
                .get("client_channel_group_inherited_channel_id")
                .and_then(|v| v.parse::<u64>().ok())
                .filter(|&id| id != 0);
        }
    }
    Ok(())
}

async fn member(client: &Client, lookup: MemberLookup<'_>) -> Result<MemberRecord, SessionError> {
    if client.status() != tsclient_rs::ClientStatus::Connected {
        return Err(SessionError::NotConnected);
    }
    let view_peer = client.view().client(lookup.client_id);
    let mut record = merge_member_record(
        view_peer.as_ref(),
        lookup.directory_row,
        lookup.channel_group_cleared,
        lookup.uid,
        lookup.client_id,
    )?;

    // Only call `clientinfo` as a best-effort fallback when critical fields are missing;
    // never fail when `b_client_info_view` (2568) is denied and ViewStore has the member.
    if record.database_id == 0 || record.channel_id == 0 {
        match tsclient_rs::get_client_properties(client, lookup.client_id, None).await {
            Ok(info) => {
                apply_client_info_fallback(
                    &mut record,
                    &info,
                    lookup.uid,
                    lookup.channel_group_cleared,
                )?;
            }
            Err(err) if err.server_error_code() == Some(512) => {
                return Err(SessionError::MemberUnavailable);
            }
            Err(err) => {
                let mapped = protocol_error(err);
                log_degraded("member.clientinfo_fallback", &mapped);
            }
        }
    }

    Ok(record)
}

fn validate_kick(
    target: KickTarget,
    power: Option<i32>,
    target_needed: Option<i32>,
    expected_channel: u64,
    current_channel: u64,
    is_self: bool,
) -> Result<(), SessionError> {
    if is_self {
        return Err(SessionError::CannotKickSelf);
    }
    if target == KickTarget::Channel
        && (expected_channel == 0 || current_channel != expected_channel)
    {
        return Err(SessionError::MemberUnavailable);
    }
    if !kick_permitted(power, target_needed) {
        let permission = match target {
            KickTarget::Channel => "i_client_kick_from_channel_power",
            KickTarget::Server => "i_client_kick_from_server_power",
        };
        return Err(SessionError::PermissionDenied {
            permission: Some(permission.to_string()),
            permission_id: None,
        });
    }
    Ok(())
}

pub(crate) async fn kick(
    client: &Client,
    tools: &mut ChannelTools,
    request: KickRequest<'_>,
) -> Result<(), SessionError> {
    let result = kick_inner(client, tools, request).await;
    match &result {
        Ok(()) => {
            info!(target: "session", target_clid = request.member.client_id, kind = ?request.target, channel_id = request.channel_id, reason_len = request.reason.trim().len(), "client kicked");
        }
        Err(error) => {
            warn!(
                target: "session",
                operation = "kick",
                code = crate::actor::command_error_code(error),
                target_clid = request.member.client_id,
                kind = ?request.target,
                channel_id = request.channel_id,
                reason_len = request.reason.len(),
                error = %error,
                "operation failed"
            );
        }
    }
    result
}

async fn kick_inner(
    client: &Client,
    tools: &mut ChannelTools,
    request: KickRequest<'_>,
) -> Result<(), SessionError> {
    if request.reason.contains('\0') {
        return Err(SessionError::Protocol("invalid kick reason".into()));
    }
    if client.status() != tsclient_rs::ClientStatus::Connected {
        return Err(SessionError::NotConnected);
    }
    let found = client.view().client(request.member.client_id);
    let record = merge_member_record(
        found.as_ref(),
        request.member.directory_row,
        false,
        request.member.uid,
        request.member.client_id,
    )?;
    let is_self = record.client_id == client.client_id();
    if is_self {
        return Err(SessionError::CannotKickSelf);
    }
    let own = access_powers(client, tools).await?;
    let power = match request.target {
        KickTarget::Channel => own.kick_channel,
        KickTarget::Server => own.kick_server,
    };
    // Target's `i_client_needed_kick_from_*_power` is enforced atomically by the server on
    // `clientkick` (mapped to `SessionError::PermissionDenied` via `2568`), avoiding an extra
    // `permoverview` roundtrip that non-admin moderators often lack permission to call.
    validate_kick(
        request.target,
        power,
        None,
        request.channel_id,
        record.channel_id,
        is_self,
    )?;
    let reason_code = match request.target {
        KickTarget::Channel => tsclient_rs::KickReason::Channel,
        KickTarget::Server => tsclient_rs::KickReason::Server,
    };
    let trimmed = request.reason.trim();
    let kick_opts = tsclient_rs::ClientKickOptions {
        reason_message: (!trimmed.is_empty()).then(|| trimmed.to_string()),
    };
    tsclient_rs::kick_client(client, record.client_id, reason_code, &kick_opts, None)
        .await
        .map_err(|err| protocol_error_with_ids(err, tools.permission_ids.as_ref()))
}

pub(crate) fn build_member_groups(
    member: &MemberRecord,
    member_add_power: Option<i32>,
    member_remove_power: Option<i32>,
    definitions: &[GroupDefinition],
    default_server_group: Option<u64>,
    default_channel_group: Option<u64>,
) -> Vec<MemberGroupView> {
    let inherited = member
        .channel_group_inherited_channel_id
        .is_some_and(|inh| inh != 0 && inh != member.channel_id);

    let can_remove_current = if inherited {
        true
    } else {
        match member.channel_group_id {
            None | Some(0) => true,
            Some(current_cgid) => {
                match definitions
                    .iter()
                    .find(|def| def.kind == GroupKind::Channel && def.id == current_cgid)
                {
                    Some(def) => channel_group_removable(member_remove_power, def),
                    None => default_channel_group == Some(current_cgid),
                }
            }
        }
    };

    let mut result = Vec::new();
    for definition in definitions {
        if !is_regular_group(definition) {
            continue;
        }
        match definition.kind {
            GroupKind::Server => {
                let toggleable = is_toggleable_server_group(definition, default_server_group);
                result.push(MemberGroupView {
                    channel_id: member.channel_id,
                    id: definition.id,
                    name: definition.name.clone(),
                    kind: GroupKind::Server,
                    member: member.server_groups.contains(&definition.id),
                    can_add: toggleable && permitted(member_add_power, definition.needed_add),
                    can_remove: toggleable
                        && permitted(member_remove_power, definition.needed_remove),
                    persistent: definition.persistent,
                    inherited: false,
                    inherited_channel_id: None,
                    sort_id: definition.sort_id,
                    icon_id: definition.icon_id,
                });
            }
            GroupKind::Channel => {
                let is_member = member.channel_group_id == Some(definition.id);
                let is_inherited = is_member && inherited;
                let inherited_channel_id = is_inherited
                    .then_some(member.channel_group_inherited_channel_id)
                    .flatten();
                result.push(MemberGroupView {
                    channel_id: member.channel_id,
                    id: definition.id,
                    name: definition.name.clone(),
                    kind: GroupKind::Channel,
                    member: is_member,
                    can_add: permitted(member_add_power, definition.needed_add)
                        && can_remove_current,
                    can_remove: permitted(member_remove_power, definition.needed_remove),
                    persistent: definition.persistent,
                    inherited: is_inherited,
                    inherited_channel_id,
                    sort_id: definition.sort_id,
                    icon_id: definition.icon_id,
                });
            }
        }
    }
    result
}

async fn groups(
    client: &Client,
    record: &MemberRecord,
    tools: &mut ChannelTools,
) -> Result<Vec<MemberGroupView>, SessionError> {
    let own = access_powers(client, tools).await?;
    let definitions = tools.ensure_definitions(client).await?;
    let server = client.view().server();
    Ok(build_member_groups(
        record,
        own.member_add,
        own.member_remove,
        &definitions,
        server.default_server_group,
        server.default_channel_group,
    ))
}

pub(crate) async fn member_groups(
    client: &Client,
    lookup: MemberLookup<'_>,
    tools: &mut ChannelTools,
) -> Result<Vec<MemberGroupView>, SessionError> {
    let result = match member(client, lookup).await {
        Ok(record) => groups(client, &record, tools).await,
        Err(error) => Err(error),
    };
    match &result {
        Ok(groups) => {
            if let Some(g) = groups
                .iter()
                .find(|g| g.kind == GroupKind::Channel && g.member && g.inherited)
            {
                debug!(
                    target: "session",
                    target_clid = lookup.client_id,
                    channel_id = g.channel_id,
                    channel_group_id = g.id,
                    inherited_channel_id = g.inherited_channel_id,
                    "member channel group inherited"
                );
            }
        }
        Err(error) => {
            warn!(
                target: "session",
                operation = "member_groups",
                code = crate::actor::command_error_code(error),
                target_clid = lookup.client_id,
                error = %error,
                "operation failed"
            );
        }
    }
    result
}

/// 校验组成员修改请求；返回 `Ok(true)` 表示需要下发协议命令，`Ok(false)` 表示目标已在请求状态（无操作）。
pub(crate) fn validate_set_member_group(
    record: &MemberRecord,
    available: &[MemberGroupView],
    group_id: u64,
    channel_id: u64,
    kind: GroupKind,
    enabled: bool,
    default_server_group: Option<u64>,
) -> Result<bool, SessionError> {
    if kind == GroupKind::Channel && (record.channel_id == 0 || record.channel_id != channel_id) {
        return Err(SessionError::MemberUnavailable);
    }
    let group = available
        .iter()
        .find(|g| g.id == group_id && g.kind == kind)
        .ok_or(SessionError::GroupUnavailable)?;
    if kind == GroupKind::Channel && !enabled {
        return Err(SessionError::GroupUnavailable);
    }
    if kind == GroupKind::Server {
        let is_non_assignable_default = match default_server_group {
            Some(default_id) => group.id == default_id,
            None => !group.persistent,
        };
        if is_non_assignable_default {
            return Err(SessionError::GroupUnavailable);
        }
    }
    let already_in_state = match kind {
        GroupKind::Server => group.member == enabled,
        GroupKind::Channel => group.member && !group.inherited,
    };
    if already_in_state {
        return Ok(false);
    }
    let allowed = if enabled {
        group.can_add
    } else {
        group.can_remove
    };
    if !allowed {
        let permission = if enabled {
            "i_group_member_add_power"
        } else {
            "i_group_member_remove_power"
        };
        return Err(SessionError::PermissionDenied {
            permission: Some(permission.to_string()),
            permission_id: None,
        });
    }
    if record.database_id == 0 {
        return Err(SessionError::MemberUnavailable);
    }
    Ok(true)
}

struct MemberGroupUpdate {
    dbid: u64,
    was_inherited: bool,
    inherited_channel_id: Option<u64>,
}

pub(crate) async fn set_member_group(
    client: &Client,
    change: MemberGroupChange<'_>,
    tools: &mut ChannelTools,
) -> Result<(), SessionError> {
    let result = set_member_group_inner(client, change, tools).await;
    match &result {
        Ok(Some(updated)) if change.kind == GroupKind::Channel => {
            info!(
                target: "session",
                target_clid = change.member.client_id,
                dbid = updated.dbid,
                group_id = change.group_id,
                kind = ?change.kind,
                channel_id = change.channel_id,
                enabled = change.enabled,
                was_inherited = updated.was_inherited,
                inherited_channel_id = updated.inherited_channel_id,
                "member group updated"
            );
        }
        Ok(Some(updated)) => {
            info!(
                target: "session",
                target_clid = change.member.client_id,
                dbid = updated.dbid,
                group_id = change.group_id,
                kind = ?change.kind,
                channel_id = change.channel_id,
                enabled = change.enabled,
                "member group updated"
            );
        }
        Ok(None) => {
            debug!(
                target: "session",
                target_clid = change.member.client_id,
                group_id = change.group_id,
                kind = ?change.kind,
                channel_id = change.channel_id,
                enabled = change.enabled,
                "member group already in requested state"
            );
        }
        Err(error) => {
            warn!(
                target: "session",
                operation = "set_member_group",
                code = crate::actor::command_error_code(error),
                target_clid = change.member.client_id,
                group_id = change.group_id,
                kind = ?change.kind,
                channel_id = change.channel_id,
                enabled = change.enabled,
                error = %error,
                "operation failed"
            );
        }
    }
    result.map(|_| ())
}

/// 成功时返回被修改成员的数据库 id 与原频道组继承状态；成员已处于目标状态（无变更）时返回 `None`。
async fn set_member_group_inner(
    client: &Client,
    change: MemberGroupChange<'_>,
    tools: &mut ChannelTools,
) -> Result<Option<MemberGroupUpdate>, SessionError> {
    let record = member(client, change.member).await?;
    let available = groups(client, &record, tools).await?;
    let default_server_group = client.view().server().default_server_group;
    let needs_command = validate_set_member_group(
        &record,
        &available,
        change.group_id,
        change.channel_id,
        change.kind,
        change.enabled,
        default_server_group,
    )?;
    if !needs_command {
        return Ok(None);
    }
    let dbid = record.database_id;
    let inherited_channel_id = (change.kind == GroupKind::Channel
        && record.channel_group_id.is_some_and(|id| id != 0))
    .then_some(record.channel_group_inherited_channel_id)
    .flatten()
    .filter(|&inh| inh != 0 && inh != record.channel_id);
    let was_inherited = inherited_channel_id.is_some();
    let result = match change.kind {
        GroupKind::Server if change.enabled => {
            tsclient_rs::add_client_to_server_group(client, change.group_id, dbid, None)
                .await
                .map_err(|err| protocol_error_with_ids(err, tools.permission_ids.as_ref()))
        }
        GroupKind::Server => {
            tsclient_rs::remove_client_from_server_group(client, change.group_id, dbid, None)
                .await
                .map_err(|err| protocol_error_with_ids(err, tools.permission_ids.as_ref()))
        }
        GroupKind::Channel => tsclient_rs::set_client_channel_group(
            client,
            change.group_id,
            record.channel_id,
            dbid,
            None,
        )
        .await
        .map_err(|err| protocol_error_with_ids(err, tools.permission_ids.as_ref())),
    };
    if result.is_err() {
        tools.definitions = None;
    }
    result.map(|()| {
        Some(MemberGroupUpdate {
            dbid,
            was_inherited,
            inherited_channel_id,
        })
    })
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
            ..Default::default()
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
                ..Default::default()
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
            ..Default::default()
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
    matches!(error, tsclient_rs::Error::ServerError { code: 524, .. })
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
                ..Default::default()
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
        ..Default::default()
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
                ..Default::default()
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
        ..Default::default()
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
                ..Default::default()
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
            ..Default::default()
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
    use std::sync::{Arc, Mutex};

    type MockResponder =
        Box<dyn Fn(&str) -> Result<Vec<Row>, tsclient_rs::Error> + Send + Sync + 'static>;

    struct ScriptedMiddleware {
        commands: Arc<Mutex<Vec<String>>>,
        responder: Arc<MockResponder>,
    }

    impl tsclient_rs::LineMiddleware for ScriptedMiddleware {
        fn wrap(&self, _: tsclient_rs::LineSender) -> tsclient_rs::LineSender {
            let commands = Arc::clone(&self.commands);
            let responder = Arc::clone(&self.responder);
            Arc::new(
                move |line: tsclient_rs::CommandLine, _opts: tsclient_rs::LineOptions| {
                    commands.lock().unwrap().push(line.text.clone());
                    let response = responder(&line.text);
                    Box::pin(async move { response })
                },
            )
        }
    }

    fn row(pairs: &[(&str, &str)]) -> Row {
        pairs
            .iter()
            .map(|&(k, v)| (k.to_string(), v.to_string()))
            .collect()
    }

    fn perm_denied(
        failed_permid: Option<u32>,
        failed_permission: Option<&str>,
    ) -> tsclient_rs::Error {
        tsclient_rs::Error::ServerError {
            code: 2568,
            server_message: "insufficient client permissions".into(),
            extra_message: None,
            failed_permission_id: failed_permid,
            failed_permission: failed_permission.map(str::to_string),
        }
    }

    async fn scripted_client(
        responder: impl Fn(&str) -> Result<Vec<Row>, tsclient_rs::Error> + Send + Sync + 'static,
    ) -> (Client, Arc<Mutex<Vec<String>>>) {
        let commands = Arc::new(Mutex::new(Vec::new()));
        let client = crate::actor::test_support::connected_test_client(
            "Self",
            tsclient_rs::ClientOptions {
                line_middleware: vec![Box::new(ScriptedMiddleware {
                    commands: Arc::clone(&commands),
                    responder: Arc::new(Box::new(responder)),
                })],
                ..Default::default()
            },
        )
        .await;
        (client, commands)
    }

    fn regular_group(
        id: u64,
        name: &str,
        kind: GroupKind,
        needed_add: Option<i32>,
        needed_remove: Option<i32>,
        persistent: bool,
    ) -> GroupDefinition {
        GroupDefinition {
            id,
            name: name.into(),
            kind,
            group_type: tsclient_rs::GroupType::Regular as i32,
            needed_add,
            needed_remove,
            persistent,
            sort_id: 0,
            icon_id: 0,
        }
    }

    #[test]
    fn member_record_merges_view_and_directory_and_rejects_identity_mismatch() {
        let view_peer = tsclient_rs::ClientInfo {
            id: 3,
            uid: Some("same".into()),
            nickname: "Clone".into(),
            channel_id: 5,
            database_id: 42,
            server_groups: Some(vec![6, 8]),
            channel_group_id: Some(5),
            channel_group_inherited_channel_id: Some(2),
            ..Default::default()
        };
        let dir_row = ClientView {
            id: 3,
            uid: "same".into(),
            nickname: "Clone".into(),
            channel_id: 5,
            server_groups: vec![8],
            channel_group_id: Some(9),
            channel_group_inherited_channel_id: None,
            ..Default::default()
        };

        // DirectoryState server_groups & paired (channel_group_id, inherited_channel_id)
        // take atomic precedence over stale ViewStore (changing 5->9 must NOT resurrect Some(2)).
        let merged =
            merge_member_record(Some(&view_peer), Some(&dir_row), false, "same", 3).unwrap();
        assert_eq!(merged.database_id, 42);
        assert_eq!(merged.server_groups, vec![8]);
        assert_eq!(merged.channel_group_id, Some(9));
        assert_eq!(merged.channel_group_inherited_channel_id, None);

        // Pinning an inherited channel group (cgid=5, inh=Some(2)) -> (cgid=5, inh=None)
        // must NOT resurrect stale ViewStore Some(2).
        let pinned_dir = ClientView {
            id: 3,
            uid: "same".into(),
            nickname: "Clone".into(),
            channel_id: 5,
            server_groups: vec![8],
            channel_group_id: Some(5),
            channel_group_inherited_channel_id: None,
            ..Default::default()
        };
        let pinned =
            merge_member_record(Some(&view_peer), Some(&pinned_dir), false, "same", 3).unwrap();
        assert_eq!(pinned.channel_group_id, Some(5));
        assert_eq!(pinned.channel_group_inherited_channel_id, None);

        // When DirectoryState has channel_group_id == None on the same channel (not cleared),
        // fallback copies BOTH (cgid, inherited) atomically from ViewStore.
        let unset_dir = ClientView {
            id: 3,
            uid: "same".into(),
            nickname: "Clone".into(),
            channel_id: 5,
            server_groups: vec![8],
            channel_group_id: None,
            channel_group_inherited_channel_id: None,
            ..Default::default()
        };
        let fallback_pair =
            merge_member_record(Some(&view_peer), Some(&unset_dir), false, "same", 3).unwrap();
        assert_eq!(fallback_pair.channel_group_id, Some(5));
        assert_eq!(fallback_pair.channel_group_inherited_channel_id, Some(2));

        // After cross-channel move cleared channel group, stale ViewStore cgid must not resurrect.
        let moved_dir = ClientView {
            id: 3,
            uid: "same".into(),
            channel_id: 10,
            server_groups: vec![8],
            channel_group_id: None,
            channel_group_inherited_channel_id: None,
            ..Default::default()
        };
        let cleared =
            merge_member_record(Some(&view_peer), Some(&moved_dir), true, "same", 3).unwrap();
        assert_eq!(cleared.channel_id, 10);
        assert_eq!(cleared.channel_group_id, None);
        assert_eq!(cleared.channel_group_inherited_channel_id, None);

        // clientinfo fallback ignores channel group when cid mismatches record.channel_id
        // or when channel_group_cleared is true, while still populating missing database_id.
        let stale_info = row(&[
            ("client_unique_identifier", "same"),
            ("client_database_id", "77"),
            ("cid", "5"),
            ("client_channel_group_id", "9"),
            ("client_channel_group_inherited_channel_id", "2"),
        ]);
        let mut mismatched_rec = MemberRecord {
            client_id: 3,
            database_id: 0,
            channel_id: 10,
            uid: "same".into(),
            server_groups: vec![8],
            channel_group_id: None,
            channel_group_inherited_channel_id: None,
        };
        apply_client_info_fallback(&mut mismatched_rec, &stale_info, "same", false).unwrap();
        assert_eq!(mismatched_rec.database_id, 77);
        assert_eq!(mismatched_rec.channel_group_id, None);
        assert_eq!(mismatched_rec.channel_group_inherited_channel_id, None);

        let matching_info = row(&[
            ("client_unique_identifier", "same"),
            ("client_database_id", "77"),
            ("cid", "10"),
            ("client_channel_group_id", "9"),
            ("client_channel_group_inherited_channel_id", "2"),
        ]);
        let mut cleared_rec = MemberRecord {
            client_id: 3,
            database_id: 0,
            channel_id: 10,
            uid: "same".into(),
            server_groups: vec![8],
            channel_group_id: None,
            channel_group_inherited_channel_id: None,
        };
        apply_client_info_fallback(&mut cleared_rec, &matching_info, "same", true).unwrap();
        assert_eq!(cleared_rec.database_id, 77);
        assert_eq!(cleared_rec.channel_group_id, None);
        assert_eq!(cleared_rec.channel_group_inherited_channel_id, None);

        let mut matching_rec = MemberRecord {
            client_id: 3,
            database_id: 0,
            channel_id: 10,
            uid: "same".into(),
            server_groups: vec![8],
            channel_group_id: None,
            channel_group_inherited_channel_id: None,
        };
        apply_client_info_fallback(&mut matching_rec, &matching_info, "same", false).unwrap();
        assert_eq!(matching_rec.database_id, 77);
        assert_eq!(matching_rec.channel_group_id, Some(9));
        assert_eq!(matching_rec.channel_group_inherited_channel_id, Some(2));

        // Mismatched UID, empty UID, or invalid client_id -> MemberUnavailable.
        assert!(matches!(
            merge_member_record(Some(&view_peer), None, false, "different", 3),
            Err(SessionError::MemberUnavailable)
        ));
        assert!(matches!(
            merge_member_record(Some(&view_peer), None, false, "", 3),
            Err(SessionError::MemberUnavailable)
        ));
        assert!(matches!(
            merge_member_record(Some(&view_peer), None, false, "same", 0),
            Err(SessionError::MemberUnavailable)
        ));
        assert!(matches!(
            merge_member_record(None, None, false, "same", 3),
            Err(SessionError::MemberUnavailable)
        ));
    }

    #[test]
    fn kick_validation_returns_typed_errors_and_checks_target_needed_power() {
        assert!(matches!(
            validate_kick(KickTarget::Channel, Some(50), None, 3, 4, false),
            Err(SessionError::MemberUnavailable)
        ));
        assert!(matches!(
            validate_kick(KickTarget::Channel, Some(50), None, 0, 0, false),
            Err(SessionError::MemberUnavailable)
        ));
        for target in [KickTarget::Channel, KickTarget::Server] {
            assert!(matches!(
                validate_kick(target, Some(75), None, 3, 3, true),
                Err(SessionError::CannotKickSelf)
            ));
            for power in [None, Some(0), Some(-1)] {
                assert!(matches!(
                    validate_kick(target, power, None, 3, 3, false),
                    Err(SessionError::PermissionDenied { .. })
                ));
            }
            assert!(matches!(
                validate_kick(target, Some(50), Some(75), 3, 3, false),
                Err(SessionError::PermissionDenied { .. })
            ));
            assert!(validate_kick(target, Some(50), Some(50), 3, 3, false).is_ok());
            assert!(validate_kick(target, Some(50), None, 3, 3, false).is_ok());
        }
        assert!(validate_kick(KickTarget::Server, Some(50), None, 3, 4, false).is_ok());
    }

    #[test]
    fn permitted_allows_zero_threshold_and_fails_closed_on_none() {
        assert!(!permitted(None, Some(0)));
        assert!(!permitted(Some(75), None));
        assert!(!permitted(None, None));
        assert!(permitted(Some(0), Some(0)));
        assert!(!permitted(Some(-1), Some(0)));
        assert!(!permitted(Some(50), Some(75)));
        assert!(permitted(Some(75), Some(75)));

        assert!(!kick_permitted(None, Some(0)));
        assert!(!kick_permitted(Some(0), Some(0)));
        assert!(!kick_permitted(Some(50), Some(75)));
        assert!(kick_permitted(Some(50), Some(50)));
        assert!(kick_permitted(Some(50), None));
    }

    #[test]
    fn permission_list_parsing_handles_omitted_and_empty_permid_and_rejects_invalid() {
        let rows = vec![
            row(&[("group_id_end", "5")]),
            row(&[("permname", "i_group_member_add_power")]),
            row(&[("permname", "")]),
            row(&[("permid", ""), ("permname", "i_group_member_remove_power")]),
            row(&[
                ("permid", "   "),
                ("permname", "i_client_kick_from_channel_power"),
            ]),
            row(&[
                ("permid", "42"),
                ("permname", "i_client_kick_from_server_power"),
            ]),
            row(&[("other", "ignored")]),
        ];
        let parsed = parse_permission_list_rows(&rows).unwrap();
        // `group_id_end` excluded before numbering; empty `permname` at slot 2 skipped without
        // shifting subsequent 1-based indices (3, 4).
        assert_eq!(parsed.get("i_group_member_add_power"), Some(&1));
        assert_eq!(parsed.get("i_group_member_remove_power"), Some(&3));
        assert_eq!(parsed.get("i_client_kick_from_channel_power"), Some(&4));
        assert_eq!(parsed.get("i_client_kick_from_server_power"), Some(&42));

        assert!(parse_permission_list_rows(&[]).is_err());
        assert!(parse_permission_list_rows(&[row(&[("permid", "0"), ("permname", "a")])]).is_err());
        assert!(
            parse_permission_list_rows(&[row(&[("permid", "abc"), ("permname", "a")])]).is_err()
        );
    }

    #[test]
    fn permget_overlay_merge_rule_handles_omitted_demotion_zero_and_unavailable() {
        // Supplies omitted TS6 kick/file powers when passive cache is None.
        assert_eq!(resolve_own_permission_value(Some(75), None, true), Some(75));
        // Overrides stale positive passive cache on demotion (permget returns 0).
        assert_eq!(resolve_own_permission_value(Some(0), Some(75), true), None);
        // Unset permission returns 0 in permget -> None (does not fail-open as Some(0)).
        assert_eq!(resolve_own_permission_value(Some(0), None, true), None);
        // Explicit passive Some(0) preserved when permget also returns 0.
        assert_eq!(
            resolve_own_permission_value(Some(0), Some(0), true),
            Some(0)
        );
        // Negative non-zero (e.g., i_client_max_avatar_filesize = -1) preserved.
        assert_eq!(resolve_own_permission_value(Some(-1), None, true), Some(-1));
        // When permget is unavailable (Guest 2568), fall back to passive cache.
        assert_eq!(
            resolve_own_permission_value(None, Some(25), false),
            Some(25)
        );
        assert_eq!(resolve_own_permission_value(None, None, false), None);
    }

    #[tokio::test]
    async fn permission_id_three_tier_fallback_and_read_only_degradation() {
        // Tier 1 fails (2568) -> Tier 2 (permidgetbyname) succeeds.
        let (client, commands) = scripted_client(|cmd| {
            if cmd == "permissionlist" {
                Err(perm_denied(
                    Some(10),
                    Some("b_serverinstance_permission_list"),
                ))
            } else if cmd.starts_with("permidgetbyname ") {
                Ok(vec![
                    row(&[
                        ("permsid", "i_client_kick_from_channel_power"),
                        ("permid", "134"),
                    ]),
                    row(&[
                        ("permsid", "i_client_kick_from_server_power"),
                        ("permid", "132"),
                    ]),
                ])
            } else if cmd.starts_with("permget ") {
                Ok(OWN_PERMISSION_NAMES
                    .iter()
                    .enumerate()
                    .map(|(i, name)| {
                        let val = if *name == "i_client_kick_from_channel_power" {
                            "75"
                        } else {
                            "0"
                        };
                        row(&[
                            ("permsid", name),
                            ("permid", &(i + 1).to_string()),
                            ("permvalue", val),
                        ])
                    })
                    .collect())
            } else {
                Ok(Vec::new())
            }
        })
        .await;
        let mut tools = ChannelTools::default();
        let view = access(&client, &mut tools).await.unwrap();
        assert_eq!(view.kick_channel_power, Some(75));
        assert!(view.can_kick_channel);
        assert!(!view.can_kick_server);
        assert!(tools.has_cached_permission_ids());
        assert!(tools.has_cached_own_permissions());
        let cmds = commands.lock().unwrap().clone();
        assert!(cmds.iter().any(|c| c == "permissionlist"));
        assert!(cmds.iter().any(|c| c.starts_with("permidgetbyname ")));

        // reset_permissions clears own_permissions & definitions while keeping permission_ids.
        tools.reset_permissions();
        assert!(tools.has_cached_permission_ids());
        assert!(!tools.has_cached_own_permissions());
        assert!(!tools.has_cached_definitions());

        // Tier 1 + Tier 2 fail (2568) -> Tier 3 (permget) resolves both IDs and own powers.
        let (client3, cmds3) = scripted_client(|cmd| {
            if cmd == "permissionlist" || cmd.starts_with("permidgetbyname ") {
                Err(perm_denied(Some(10), None))
            } else if cmd.starts_with("permget ") {
                Ok(all_used_permission_names()
                    .iter()
                    .enumerate()
                    .map(|(i, name)| {
                        let val = if *name == "i_client_kick_from_server_power" {
                            "75"
                        } else {
                            "0"
                        };
                        row(&[
                            ("permsid", name),
                            ("permid", &(i + 100).to_string()),
                            ("permvalue", val),
                        ])
                    })
                    .collect())
            } else {
                Ok(Vec::new())
            }
        })
        .await;
        let mut tools3 = ChannelTools::default();
        let view3 = access(&client3, &mut tools3).await.unwrap();
        assert_eq!(view3.kick_server_power, Some(75));
        assert!(view3.can_kick_server);
        assert_eq!(
            cmds3
                .lock()
                .unwrap()
                .iter()
                .filter(|c| c.starts_with("permget "))
                .count(),
            1,
            "Tier 3 permget must seed own_permissions without a duplicate permget roundtrip"
        );

        // Tier 3 (permget) succeeds with omitted permid (id == 0 on every row):
        // own_permissions must be retained and both access() and channel_file_access()
        // must still resolve permissions via permsid.
        let (client3_zero_id, cmds3_zero) = scripted_client(|cmd| {
            if cmd == "permissionlist" || cmd.starts_with("permidgetbyname ") {
                Err(perm_denied(Some(10), None))
            } else if cmd.starts_with("permget ") {
                Ok(all_used_permission_names()
                    .iter()
                    .map(|name| {
                        let val = match *name {
                            "i_client_kick_from_channel_power" => "75",
                            "i_ft_file_browse_power" => "25",
                            _ => "0",
                        };
                        row(&[("permsid", name), ("permid", "0"), ("permvalue", val)])
                    })
                    .collect())
            } else {
                Ok(Vec::new())
            }
        })
        .await;
        let mut tools3_zero = ChannelTools::default();
        let view3_zero = access(&client3_zero_id, &mut tools3_zero).await.unwrap();
        assert_eq!(view3_zero.kick_channel_power, Some(75));
        assert!(view3_zero.can_kick_channel);
        let files3_zero =
            channel_file_access(&client3_zero_id, &mut tools3_zero, 5, 5, None, false)
                .await
                .unwrap();
        assert!(files3_zero.can_browse);
        assert!(!files3_zero.can_upload);
        assert_eq!(
            cmds3_zero
                .lock()
                .unwrap()
                .iter()
                .filter(|c| c.starts_with("permget "))
                .count(),
            1
        );

        // All 3 tiers fail with 2568: read-only access() and channel_file_access() fail closed
        // without error, while explicit kick() returns typed PermissionDenied.
        let (denied_client, _) = scripted_client(|_| Err(perm_denied(Some(10), None))).await;
        let mut denied_tools = ChannelTools::default();
        let degraded_access = access(&denied_client, &mut denied_tools).await.unwrap();
        assert_eq!(degraded_access, AccessView::default());
        let degraded_files =
            channel_file_access(&denied_client, &mut denied_tools, 5, 5, None, false)
                .await
                .unwrap();
        assert!(!degraded_files.can_browse);
        assert!(!degraded_files.can_upload);

        let peer_row = ClientView {
            id: 9,
            uid: "peer-9".into(),
            channel_id: 5,
            ..Default::default()
        };
        let kick_err = kick(
            &denied_client,
            &mut denied_tools,
            KickRequest {
                member: MemberLookup {
                    uid: "peer-9",
                    client_id: 9,
                    directory_row: Some(&peer_row),
                    channel_group_cleared: false,
                },
                channel_id: 5,
                target: KickTarget::Channel,
                reason: "test",
            },
        )
        .await
        .unwrap_err();
        assert!(matches!(kick_err, SessionError::PermissionDenied { .. }));
    }

    #[test]
    fn raw_group_parsing_fails_closed_preserves_save_db_and_sorts_canonically() {
        let sg_rows = vec![
            row(&[
                ("sgid", "8"),
                ("name", "Guest"),
                ("type", "1"),
                ("savedb", "0"),
                ("sortid", "0"),
                ("iconid", "0"),
                ("n_member_addp", "0"),
                ("n_member_removep", "0"),
            ]),
            row(&[
                ("sgid", "6"),
                ("name", "Server Admin"),
                ("type", "1"),
                ("savedb", "1"),
                ("sortid", "10"),
                ("iconid", "-100"),
                ("n_member_addp", "75"),
                ("n_member_removep", "75"),
            ]),
            row(&[
                ("sgid", "7"),
                ("name", "NoWirePower"),
                ("type", "1"),
                ("savedb", "1"),
                ("sortid", "0"),
                ("n_member_addp", ""),
            ]),
            row(&[
                ("sgid", "9"),
                ("name", "Moderator"),
                ("type", "1"),
                ("savedb", "0"),
                ("sortid", "5"),
                ("n_member_addp", "50"),
                ("n_member_removep", "50"),
            ]),
        ];
        let mut defs = parse_raw_server_groups(&sg_rows);
        let cg_rows = vec![row(&[
            ("cgid", "5"),
            ("name", "Channel Guest"),
            ("type", "1"),
            ("savedb", "0"),
            ("sortid", "0"),
            ("n_member_addp", "0"),
            ("n_member_removep", "0"),
        ])];
        defs.extend(parse_raw_channel_groups(&cg_rows));
        sort_group_definitions(&mut defs);

        // Positive sort_id ascending first (5, 10), then sort_id == 0 by id ascending (7, 8).
        let sg_ids: Vec<u64> = defs
            .iter()
            .filter(|d| d.kind == GroupKind::Server)
            .map(|d| d.id)
            .collect();
        assert_eq!(sg_ids, vec![9, 6, 7, 8]);

        let admin = defs.iter().find(|d| d.id == 6).unwrap();
        assert_eq!(admin.icon_id, (-100_i32) as u32);
        let no_power = defs.iter().find(|d| d.id == 7).unwrap();
        assert_eq!(no_power.needed_add, None);
        assert_eq!(no_power.needed_remove, None);
        let cg = defs.iter().find(|d| d.kind == GroupKind::Channel).unwrap();
        assert!(
            !cg.persistent,
            "channel group persistent must reflect savedb"
        );
    }

    #[test]
    fn default_server_group_temporary_groups_and_channel_group_inheritance() {
        let default_saved_sg =
            regular_group(8, "DefaultSaved", GroupKind::Server, Some(0), Some(0), true);
        let temp_non_default_sg =
            regular_group(12, "TempVIP", GroupKind::Server, Some(50), Some(50), false);
        let ch_guest = regular_group(8, "Guest", GroupKind::Channel, Some(0), Some(0), false);
        let ch_admin = regular_group(
            5,
            "Channel Admin",
            GroupKind::Channel,
            Some(50),
            Some(50),
            true,
        );
        let non_regular_ch = GroupDefinition {
            id: 99,
            name: "TemplateSpecial".into(),
            kind: GroupKind::Channel,
            group_type: tsclient_rs::GroupType::Template as i32,
            needed_add: Some(75),
            needed_remove: Some(75),
            persistent: true,
            sort_id: 0,
            icon_id: 0,
        };
        let defs = vec![
            default_saved_sg,
            temp_non_default_sg,
            ch_guest,
            ch_admin,
            non_regular_ch,
        ];

        // 1. Default server group with savedb=1 is protected; non-default temp server group is toggleable.
        let record = MemberRecord {
            client_id: 2,
            database_id: 20,
            channel_id: 10,
            uid: "u2".into(),
            server_groups: vec![8],
            channel_group_id: Some(8),
            channel_group_inherited_channel_id: None,
        };
        let views = build_member_groups(&record, Some(50), None, &defs, Some(8), Some(8));
        let sg8 = views
            .iter()
            .find(|g| g.kind == GroupKind::Server && g.id == 8)
            .unwrap();
        assert!(!sg8.can_add && !sg8.can_remove);
        let sg12 = views
            .iter()
            .find(|g| g.kind == GroupKind::Server && g.id == 12)
            .unwrap();
        assert!(sg12.can_add && !sg12.persistent);
        assert!(matches!(
            validate_set_member_group(&record, &views, 8, 10, GroupKind::Server, false, Some(8)),
            Err(SessionError::GroupUnavailable)
        ));
        // Actor with add=50, remove=None can still replace Guest (needed_remove=0)!
        let cg5 = views
            .iter()
            .find(|g| g.kind == GroupKind::Channel && g.id == 5)
            .unwrap();
        assert!(cg5.can_add);
        // Removing a channel group directly returns GroupUnavailable.
        assert!(matches!(
            validate_set_member_group(&record, &views, 8, 10, GroupKind::Channel, false, Some(8)),
            Err(SessionError::GroupUnavailable)
        ));

        // 2. Inherited channel group: member=true, inherited=true, can_add=true, pinning allowed!
        let inherited_record = MemberRecord {
            client_id: 3,
            database_id: 30,
            channel_id: 15,
            uid: "u3".into(),
            server_groups: vec![8],
            channel_group_id: Some(5),
            channel_group_inherited_channel_id: Some(10),
        };
        let inh_views =
            build_member_groups(&inherited_record, Some(50), None, &defs, Some(8), Some(8));
        let inh_cg5 = inh_views
            .iter()
            .find(|g| g.kind == GroupKind::Channel && g.id == 5)
            .unwrap();
        assert!(inh_cg5.member);
        assert!(inh_cg5.inherited);
        assert_eq!(inh_cg5.inherited_channel_id, Some(10));
        assert!(inh_cg5.can_add);
        assert!(
            validate_set_member_group(
                &inherited_record,
                &inh_views,
                5,
                15,
                GroupKind::Channel,
                true,
                Some(8)
            )
            .unwrap(),
            "pinning an inherited channel group to child channel must issue command"
        );
        // Already-direct assignment on the same channel is a no-op (Ok(false)).
        let direct_record = MemberRecord {
            channel_group_inherited_channel_id: None,
            ..inherited_record
        };
        let direct_views =
            build_member_groups(&direct_record, Some(50), Some(50), &defs, Some(8), Some(8));
        assert!(
            !validate_set_member_group(
                &direct_record,
                &direct_views,
                5,
                15,
                GroupKind::Channel,
                true,
                Some(8)
            )
            .unwrap(),
            "already-direct channel group assignment must be a no-op"
        );

        // 3. Direct non-Regular current channel group (needed_remove=75) blocks replacement when remove_power=50.
        let non_reg_record = MemberRecord {
            client_id: 4,
            database_id: 40,
            channel_id: 10,
            uid: "u4".into(),
            server_groups: vec![8],
            channel_group_id: Some(99),
            channel_group_inherited_channel_id: None,
        };
        let blocked_views =
            build_member_groups(&non_reg_record, Some(75), Some(50), &defs, Some(8), Some(8));
        assert!(
            !blocked_views.iter().any(|g| g.id == 99),
            "non-Regular groups must not be displayed"
        );
        let cg5_blocked = blocked_views
            .iter()
            .find(|g| g.kind == GroupKind::Channel && g.id == 5)
            .unwrap();
        assert!(!cg5_blocked.can_add);
        assert!(matches!(
            validate_set_member_group(
                &non_reg_record,
                &blocked_views,
                5,
                10,
                GroupKind::Channel,
                true,
                Some(8)
            ),
            Err(SessionError::PermissionDenied { .. })
        ));

        // 4. database_id == 0 rejected with MemberUnavailable.
        let zero_dbid = MemberRecord {
            database_id: 0,
            ..record
        };
        assert!(matches!(
            validate_set_member_group(&zero_dbid, &views, 12, 10, GroupKind::Server, true, Some(8)),
            Err(SessionError::MemberUnavailable)
        ));
    }

    #[tokio::test]
    async fn ensure_definitions_never_caches_empty_2568_and_member_groups_skips_clientinfo() {
        let allow_groups = Arc::new(std::sync::atomic::AtomicBool::new(false));
        let allow_flag = Arc::clone(&allow_groups);
        let (client, commands) = scripted_client(move |cmd| {
            if cmd == "permissionlist" {
                Ok(vec![
                    row(&[("permname", "i_group_member_add_power")]),
                    row(&[("permname", "i_group_member_remove_power")]),
                ])
            } else if cmd.starts_with("permget ") {
                Err(perm_denied(
                    Some(1),
                    Some("b_client_permissionoverview_own"),
                ))
            } else if cmd == "servergrouplist" {
                if allow_flag.load(std::sync::atomic::Ordering::Relaxed) {
                    Ok(vec![row(&[
                        ("sgid", "6"),
                        ("name", "Admin"),
                        ("type", "1"),
                        ("savedb", "1"),
                        ("n_member_addp", "75"),
                        ("n_member_removep", "75"),
                    ])])
                } else {
                    Err(perm_denied(Some(2), None))
                }
            } else if cmd == "channelgrouplist" {
                if allow_flag.load(std::sync::atomic::Ordering::Relaxed) {
                    Ok(vec![row(&[
                        ("cgid", "8"),
                        ("name", "Guest"),
                        ("type", "1"),
                        ("savedb", "0"),
                        ("n_member_addp", "0"),
                        ("n_member_removep", "0"),
                    ])])
                } else {
                    Err(perm_denied(Some(3), None))
                }
            } else if cmd.starts_with("clientinfo ") {
                Err(perm_denied(Some(4), Some("b_client_info_view")))
            } else {
                Ok(Vec::new())
            }
        })
        .await;
        let mut tools = ChannelTools::default();

        // First call gets 2568 -> returns empty and MUST NOT cache for 30s.
        let first = tools.ensure_definitions(&client).await.unwrap();
        assert!(first.is_empty());
        assert!(!tools.has_cached_definitions());

        // Once permissions allow group listing, immediate retry succeeds and caches!
        allow_groups.store(true, std::sync::atomic::Ordering::Relaxed);
        let second = tools.ensure_definitions(&client).await.unwrap();
        assert_eq!(second.len(), 2);
        assert!(tools.has_cached_definitions());

        // member_groups degrades cleanly even if clientinfo returns 2568, and set_member_group
        // rejects database_id == 0 before issuing any servergroupaddclient command.
        let dir_row = ClientView {
            id: 5,
            uid: "peer-5".into(),
            channel_id: 10,
            server_groups: vec![6],
            ..Default::default()
        };
        let listed = member_groups(
            &client,
            MemberLookup {
                uid: "peer-5",
                client_id: 5,
                directory_row: Some(&dir_row),
                channel_group_cleared: false,
            },
            &mut tools,
        )
        .await
        .unwrap();
        assert_eq!(listed.len(), 2);
        // set_member_group with insufficient remove power (permget 2568, no passive power)
        // must reject with PermissionDenied and issue zero servergroupdelclient commands.
        let set_err = set_member_group(
            &client,
            MemberGroupChange {
                member: MemberLookup {
                    uid: "peer-5",
                    client_id: 5,
                    directory_row: Some(&dir_row),
                    channel_group_cleared: false,
                },
                group_id: 6,
                channel_id: 10,
                kind: GroupKind::Server,
                enabled: false,
            },
            &mut tools,
        )
        .await
        .unwrap_err();
        assert!(matches!(
            set_err,
            SessionError::PermissionDenied {
                permission: Some(ref name),
                permission_id: None,
            } if name == "i_group_member_remove_power"
        ));
        assert!(!commands.lock().unwrap().iter().any(
            |c| c.starts_with("servergroupaddclient") || c.starts_with("servergroupdelclient")
        ));

        // reset_definitions invalidates 30s group definitions cache without wiping permission_ids.
        tools.reset_definitions();
        assert!(tools.has_cached_permission_ids());
        assert!(!tools.has_cached_definitions());

        // End-to-end: admin with sufficient power targeting a peer with database_id == 0
        // (and clientinfo returning 2568) is rejected with MemberUnavailable before any wire write.
        let (admin_client, admin_cmds) = scripted_client(|cmd| {
            if cmd == "permissionlist" {
                Ok(all_used_permission_names()
                    .iter()
                    .map(|name| row(&[("permname", name)]))
                    .collect())
            } else if cmd.starts_with("permget ") {
                Ok(OWN_PERMISSION_NAMES
                    .iter()
                    .enumerate()
                    .map(|(i, name)| {
                        row(&[
                            ("permsid", name),
                            ("permid", &(i + 1).to_string()),
                            ("permvalue", "75"),
                        ])
                    })
                    .collect())
            } else if cmd == "servergrouplist" {
                Ok(vec![row(&[
                    ("sgid", "6"),
                    ("name", "Admin"),
                    ("type", "1"),
                    ("savedb", "1"),
                    ("n_member_addp", "75"),
                    ("n_member_removep", "75"),
                ])])
            } else if cmd == "channelgrouplist" {
                Ok(Vec::new())
            } else if cmd.starts_with("clientinfo ") {
                Err(perm_denied(Some(4), Some("b_client_info_view")))
            } else {
                Ok(Vec::new())
            }
        })
        .await;
        let mut admin_tools = ChannelTools::default();
        let zero_db_err = set_member_group(
            &admin_client,
            MemberGroupChange {
                member: MemberLookup {
                    uid: "peer-5",
                    client_id: 5,
                    directory_row: Some(&dir_row),
                    channel_group_cleared: false,
                },
                group_id: 6,
                channel_id: 10,
                kind: GroupKind::Server,
                enabled: false,
            },
            &mut admin_tools,
        )
        .await
        .unwrap_err();
        assert!(matches!(zero_db_err, SessionError::MemberUnavailable));
        assert!(!admin_cmds.lock().unwrap().iter().any(
            |c| c.starts_with("servergroupdelclient") || c.starts_with("servergroupaddclient")
        ));
    }

    #[tokio::test]
    async fn channel_file_access_never_uses_own_needed_and_handles_2568_and_cross_channel() {
        // 1. channelpermlist returns 2568 -> Guest with browse=25 (via permget) still gets can_browse=true,
        //    never substituted with own("i_ft_needed_*"), unset upload stays false.
        let (guest_client, _) = scripted_client(|cmd| {
            if cmd == "permissionlist" {
                Ok(all_used_permission_names()
                    .iter()
                    .map(|name| row(&[("permname", name)]))
                    .collect())
            } else if cmd.starts_with("permget ") {
                Ok(OWN_PERMISSION_NAMES
                    .iter()
                    .enumerate()
                    .map(|(i, name)| {
                        let val = if *name == "i_ft_file_browse_power" {
                            "25"
                        } else {
                            "0"
                        };
                        row(&[
                            ("permsid", name),
                            ("permid", &(i + 1).to_string()),
                            ("permvalue", val),
                        ])
                    })
                    .collect())
            } else if cmd.starts_with("channelpermlist ") {
                Err(perm_denied(
                    Some(99),
                    Some("b_virtualserver_channel_permission_list"),
                ))
            } else {
                Ok(Vec::new())
            }
        })
        .await;
        let mut guest_tools = ChannelTools::default();
        let guest_files = channel_file_access(&guest_client, &mut guest_tools, 5, 5, None, false)
            .await
            .unwrap();
        assert!(guest_files.can_browse);
        assert!(!guest_files.can_upload);
        assert!(!guest_files.can_delete);

        // 2. channelpermlist succeeds with upload needed=75 -> user with upload=50 cannot upload,
        //    while absent browse needed defaults to 0 so browse=25 succeeds.
        let (mod_client, _) = scripted_client(|cmd| {
            if cmd == "permissionlist" {
                Ok(all_used_permission_names()
                    .iter()
                    .map(|name| row(&[("permname", name)]))
                    .collect())
            } else if cmd.starts_with("permget ") {
                Ok(OWN_PERMISSION_NAMES
                    .iter()
                    .enumerate()
                    .map(|(i, name)| {
                        let val = match *name {
                            "i_ft_file_browse_power" => "25",
                            "i_ft_file_upload_power" => "50",
                            "i_ft_file_download_power" => "50",
                            _ => "0",
                        };
                        row(&[
                            ("permsid", name),
                            ("permid", &(i + 1).to_string()),
                            ("permvalue", val),
                        ])
                    })
                    .collect())
            } else if cmd.starts_with("channelpermlist ") {
                Ok(vec![row(&[
                    ("permsid", "i_ft_needed_file_upload_power"),
                    ("permvalue", "75"),
                ])])
            } else {
                Ok(Vec::new())
            }
        })
        .await;
        let mut mod_tools = ChannelTools::default();
        let mod_files = channel_file_access(&mod_client, &mut mod_tools, 5, 5, None, false)
            .await
            .unwrap();
        assert!(mod_files.can_browse);
        assert!(!mod_files.can_upload);
        assert!(mod_files.can_download);
        assert!(!mod_files.can_delete);

        // 2b. resolve_self_channel_group_id skips stale self_view.channel_group_id when
        //     self_channel_group_cleared is true or self_view is still on the previous channel.
        let stale_self_view = tsclient_rs::ClientInfo {
            id: 1,
            channel_id: 5,
            channel_group_id: Some(9),
            ..Default::default()
        };
        let moved_self_dir = ClientView {
            id: 1,
            channel_id: 10,
            channel_group_id: None,
            ..Default::default()
        };
        assert_eq!(
            resolve_self_channel_group_id(Some(&moved_self_dir), Some(&stale_self_view), 10, true),
            None
        );
        assert_eq!(
            resolve_self_channel_group_id(Some(&moved_self_dir), Some(&stale_self_view), 10, false),
            None
        );
        let same_channel_view = tsclient_rs::ClientInfo {
            id: 1,
            channel_id: 10,
            channel_group_id: Some(8),
            ..Default::default()
        };
        assert_eq!(
            resolve_self_channel_group_id(
                Some(&moved_self_dir),
                Some(&same_channel_view),
                10,
                true
            ),
            None
        );
        assert_eq!(
            resolve_self_channel_group_id(
                Some(&moved_self_dir),
                Some(&same_channel_view),
                10,
                false
            ),
            Some(8)
        );

        // 3. Cross-channel effective group chain and conservative power resolution.
        let memberships = vec![tsclient_rs::ChannelGroupMembership {
            channel_id: 2,
            database_id: 10,
            group_id: 5,
        }];
        assert_eq!(
            resolve_effective_channel_group(&[5, 2, 1], &memberships, Some(8)),
            Some(5)
        );
        assert_eq!(
            resolve_effective_channel_group(&[9, 1], &memberships, Some(8)),
            Some(8)
        );

        let admin_own = FilePowers {
            browse: Some(75),
            upload: Some(75),
            download: Some(75),
            create_directory: Some(75),
            rename: Some(75),
            delete: Some(75),
        };
        // Server Admin with skip_channelgroup_permissions retains all powers cross-channel.
        assert_eq!(
            resolve_cross_channel_file_powers(
                admin_own,
                true,
                Some(5),
                Some(8),
                CrossChannelGroupResolution::DifferentGroup {
                    target_group_perms: None,
                },
            ),
            admin_own
        );
        // Non-admin Channel Admin (cgid=5 != default 8) viewing another channel with unknown group
        // fails closed on mutations while keeping browse/download.
        let degraded = resolve_cross_channel_file_powers(
            admin_own,
            false,
            Some(5),
            Some(8),
            CrossChannelGroupResolution::Unknown,
        );
        assert_eq!(degraded.browse, Some(75));
        assert_eq!(degraded.upload, None);
        assert_eq!(degraded.create_directory, None);
        assert_eq!(degraded.rename, None);
        assert_eq!(degraded.delete, None);

        // Guest in current channel (cgid=8 == default 8) viewing channel where they are Channel Admin
        // overlays target channel group powers onto server-group baseline.
        let guest_own = FilePowers {
            browse: Some(25),
            ..Default::default()
        };
        let target_ca = FilePowers {
            upload: Some(50),
            delete: Some(50),
            ..Default::default()
        };
        let overlaid = resolve_cross_channel_file_powers(
            guest_own,
            false,
            Some(8),
            Some(8),
            CrossChannelGroupResolution::DifferentGroup {
                target_group_perms: Some(target_ca),
            },
        );
        assert_eq!(overlaid.browse, Some(25));
        assert_eq!(overlaid.upload, Some(50));
        assert_eq!(overlaid.delete, Some(50));
    }

    #[test]
    fn protocol_error_maps_2568_with_id_lookup_and_512_to_typed_variants() {
        let mut ids = HashMap::new();
        ids.insert("i_client_kick_from_server_power".to_string(), 132);
        let mapped_2568 = protocol_error_with_ids(perm_denied(Some(132), None), Some(&ids));
        assert!(matches!(
            mapped_2568,
            SessionError::PermissionDenied {
                permission: Some(ref name),
                permission_id: Some(132),
            } if name == "i_client_kick_from_server_power"
        ));

        let mapped_512 = protocol_error(tsclient_rs::Error::ServerError {
            code: 512,
            server_message: "invalid clientID".into(),
            extra_message: None,
            failed_permission_id: None,
            failed_permission: None,
        });
        assert!(matches!(mapped_512, SessionError::MemberUnavailable));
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
    fn definitions_from_view_store_groups_fail_closed_on_zero_except_default_channel_remove() {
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
                sort_id: 1,
                icon_id: Some(300),
                member_add_power: 75,
                member_remove_power: 70,
                ..Default::default()
            },
            tsclient_rs::ServerGroup {
                id: 7,
                name: "ZeroWirePower".into(),
                group_type: tsclient_rs::GroupType::Regular as i32,
                save_db: true,
                sort_id: 2,
                member_add_power: 0,
                member_remove_power: 0,
                ..Default::default()
            },
        ];
        let channel_groups = vec![
            tsclient_rs::ChannelGroup {
                id: 5,
                name: "Channel Admin".into(),
                group_type: tsclient_rs::GroupType::Regular as i32,
                save_db: false,
                sort_id: 2,
                icon_id: Some(400),
                member_add_power: 50,
                member_remove_power: 0,
                ..Default::default()
            },
            tsclient_rs::ChannelGroup {
                id: 8,
                name: "Guest".into(),
                group_type: tsclient_rs::GroupType::Regular as i32,
                save_db: false,
                sort_id: 3,
                member_add_power: 0,
                member_remove_power: 0,
                ..Default::default()
            },
        ];
        let defs = definitions_from_groups(&server_groups, &channel_groups, Some(8));
        assert_eq!(defs.len(), 5);
        // Server Admin (sort_id=1) sorts before ZeroWirePower (sort_id=2) and Template (sort_id=0).
        assert_eq!(defs[0].id, 6);
        assert_eq!(defs[0].kind, GroupKind::Server);
        assert_eq!(defs[0].needed_add, Some(75));
        assert_eq!(defs[0].needed_remove, Some(70));
        assert!(defs[0].persistent);
        assert_eq!(defs[0].icon_id, 300);

        // Non-default 0 power in ViewStore fallback maps to None (fail-closed!).
        assert_eq!(defs[1].id, 7);
        assert_eq!(defs[1].needed_add, None);
        assert_eq!(defs[1].needed_remove, None);

        assert_eq!(defs[2].id, 1);
        assert_eq!(defs[2].group_type, tsclient_rs::GroupType::Template as i32);

        // Non-default channel group with remove=0 fails closed (None).
        assert_eq!(defs[3].id, 5);
        assert_eq!(defs[3].kind, GroupKind::Channel);
        assert!(!defs[3].persistent);
        assert_eq!(defs[3].icon_id, 400);
        assert_eq!(defs[3].needed_add, Some(50));
        assert_eq!(defs[3].needed_remove, None);

        // Default channel group (Guest=8): add=0 stays fail-closed (None), remove=0 maps to Some(0)
        // so moderators can still promote Guest out of default channel group.
        assert_eq!(defs[4].id, 8);
        assert_eq!(defs[4].needed_add, None);
        assert_eq!(defs[4].needed_remove, Some(0));
    }

    #[test]
    fn access_capabilities_check_needed_powers_and_group_persistence() {
        assert!(!kick_power_permitted(None));
        assert!(!kick_power_permitted(Some(0)));
        assert!(!kick_power_permitted(Some(-5)));
        assert!(kick_power_permitted(Some(1)));
        assert!(kick_power_permitted(Some(75)));

        let temp_group = regular_group(1, "Temp", GroupKind::Server, Some(10), Some(10), false);
        let admin_server_group =
            regular_group(6, "Admin", GroupKind::Server, Some(75), Some(75), true);
        let mod_channel_group = regular_group(
            9,
            "Channel Mod",
            GroupKind::Channel,
            Some(50),
            Some(50),
            true,
        );
        let guest_channel_group =
            regular_group(8, "Guest", GroupKind::Channel, Some(0), Some(0), false);

        // Without default_server_group, non-persistent server group falls back to non-toggleable.
        assert!(!can_manage_any_group(
            Some(40),
            Some(40),
            &[temp_group.clone(), admin_server_group.clone()],
            None,
            None,
        ));
        // With default_server_group = Some(99), non-default temp Regular server group IS manageable.
        assert!(can_manage_any_group(
            Some(40),
            Some(40),
            &[temp_group.clone(), admin_server_group.clone()],
            Some(99),
            None,
        ));
        // Channel group requires both add and removable current group capability.
        assert!(!can_manage_any_group(
            Some(60),
            Some(0),
            std::slice::from_ref(&mod_channel_group),
            None,
            None,
        ));
        assert!(can_manage_any_group(
            Some(50),
            Some(50),
            std::slice::from_ref(&mod_channel_group),
            None,
            None,
        ));
        // Guest with explicit 0/0 powers cannot manage members when only default channel group is 0/0.
        assert!(!can_manage_any_group(
            Some(0),
            Some(0),
            &[guest_channel_group.clone(), mod_channel_group.clone()],
            Some(8),
            Some(8),
        ));
        // Moderator with add=50, remove=None can promote Guest (needed_remove=0) to Channel Mod!
        assert!(can_manage_any_group(
            Some(50),
            None,
            &[guest_channel_group, mod_channel_group],
            Some(8),
            Some(8),
        ));
        // Persistent server group matching add or remove power -> true.
        assert!(can_manage_any_group(
            Some(75),
            Some(0),
            &[temp_group, admin_server_group],
            None,
            None,
        ));
    }

    #[test]
    fn file_power_gating_fails_closed() {
        assert!(!file_power_permitted(None, None));
        assert!(!file_power_permitted(None, Some(0)));
        assert!(!file_power_permitted(Some(0), None));
        assert!(file_power_permitted(Some(0), Some(0)));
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

    #[tokio::test]
    async fn channel_group_inheritance_logging_covers_member_groups_and_set_member_group() {
        use std::collections::BTreeMap;
        use tracing::field::{Field, Visit};
        use tracing::instrument::WithSubscriber;
        use tracing_subscriber::layer::{Context, SubscriberExt};

        #[derive(Default)]
        struct FieldCollector(BTreeMap<String, String>);

        impl Visit for FieldCollector {
            fn record_str(&mut self, field: &Field, value: &str) {
                self.0.insert(field.name().to_string(), value.to_string());
            }

            fn record_debug(&mut self, field: &Field, value: &dyn std::fmt::Debug) {
                self.0
                    .insert(field.name().to_string(), format!("{value:?}"));
            }
        }

        struct CapturedEvent {
            target: &'static str,
            level: tracing::Level,
            fields: BTreeMap<String, String>,
        }

        struct CaptureLayer {
            events: Arc<Mutex<Vec<CapturedEvent>>>,
        }

        impl<S: tracing::Subscriber> tracing_subscriber::Layer<S> for CaptureLayer {
            fn on_event(&self, event: &tracing::Event<'_>, _ctx: Context<'_, S>) {
                let mut collector = FieldCollector::default();
                event.record(&mut collector);
                self.events.lock().unwrap().push(CapturedEvent {
                    target: event.metadata().target(),
                    level: *event.metadata().level(),
                    fields: collector.0,
                });
            }
        }

        let (client, _) = scripted_client(|cmd| {
            if cmd == "permissionlist" {
                Ok(all_used_permission_names()
                    .iter()
                    .map(|name| row(&[("permname", name)]))
                    .collect())
            } else if cmd.starts_with("permget ") {
                Ok(OWN_PERMISSION_NAMES
                    .iter()
                    .enumerate()
                    .map(|(i, name)| {
                        row(&[
                            ("permsid", name),
                            ("permid", &(i + 1).to_string()),
                            ("permvalue", "75"),
                        ])
                    })
                    .collect())
            } else if cmd == "servergrouplist" {
                Ok(vec![row(&[
                    ("sgid", "6"),
                    ("name", "Admin"),
                    ("type", "1"),
                    ("savedb", "1"),
                    ("n_member_addp", "75"),
                    ("n_member_removep", "75"),
                ])])
            } else if cmd == "channelgrouplist" {
                Ok(vec![
                    row(&[
                        ("cgid", "5"),
                        ("name", "Channel Admin"),
                        ("type", "1"),
                        ("savedb", "1"),
                        ("n_member_addp", "50"),
                        ("n_member_removep", "50"),
                    ]),
                    row(&[
                        ("cgid", "8"),
                        ("name", "Guest"),
                        ("type", "1"),
                        ("savedb", "0"),
                        ("n_member_addp", "0"),
                        ("n_member_removep", "0"),
                    ]),
                ])
            } else if cmd.starts_with("clientinfo ") {
                Ok(vec![row(&[
                    ("client_unique_identifier", "peer-5"),
                    ("client_database_id", "50"),
                    ("cid", "15"),
                ])])
            } else {
                Ok(Vec::new())
            }
        })
        .await;

        let captured = Arc::new(Mutex::new(Vec::new()));
        let subscriber = tracing_subscriber::registry().with(CaptureLayer {
            events: Arc::clone(&captured),
        });

        let inherited_row = ClientView {
            id: 5,
            uid: "peer-5".into(),
            channel_id: 15,
            server_groups: Vec::new(),
            channel_group_id: Some(5),
            channel_group_inherited_channel_id: Some(10),
            ..Default::default()
        };
        let direct_row = ClientView {
            channel_group_inherited_channel_id: None,
            ..inherited_row.clone()
        };

        async {
            let mut tools = ChannelTools::default();

            // 1. member_groups logs DEBUG for inherited channel group.
            member_groups(
                &client,
                MemberLookup {
                    uid: "peer-5",
                    client_id: 5,
                    directory_row: Some(&inherited_row),
                    channel_group_cleared: false,
                },
                &mut tools,
            )
            .await
            .unwrap();

            // 2. member_groups emits no inheritance log when channel group is direct.
            member_groups(
                &client,
                MemberLookup {
                    uid: "peer-5",
                    client_id: 5,
                    directory_row: Some(&direct_row),
                    channel_group_cleared: false,
                },
                &mut tools,
            )
            .await
            .unwrap();

            // 3. Pinning an inherited channel group onto child channel records was_inherited=true.
            set_member_group(
                &client,
                MemberGroupChange {
                    member: MemberLookup {
                        uid: "peer-5",
                        client_id: 5,
                        directory_row: Some(&inherited_row),
                        channel_group_cleared: false,
                    },
                    group_id: 5,
                    channel_id: 15,
                    kind: GroupKind::Channel,
                    enabled: true,
                },
                &mut tools,
            )
            .await
            .unwrap();

            // 4. Overriding an inherited channel group records was_inherited=true & source channel.
            set_member_group(
                &client,
                MemberGroupChange {
                    member: MemberLookup {
                        uid: "peer-5",
                        client_id: 5,
                        directory_row: Some(&inherited_row),
                        channel_group_cleared: false,
                    },
                    group_id: 8,
                    channel_id: 15,
                    kind: GroupKind::Channel,
                    enabled: true,
                },
                &mut tools,
            )
            .await
            .unwrap();

            // 5. Replacing a direct channel group records was_inherited=false without inherited_channel_id.
            set_member_group(
                &client,
                MemberGroupChange {
                    member: MemberLookup {
                        uid: "peer-5",
                        client_id: 5,
                        directory_row: Some(&direct_row),
                        channel_group_cleared: false,
                    },
                    group_id: 8,
                    channel_id: 15,
                    kind: GroupKind::Channel,
                    enabled: true,
                },
                &mut tools,
            )
            .await
            .unwrap();

            // 6. Server group update omits channel inheritance fields.
            set_member_group(
                &client,
                MemberGroupChange {
                    member: MemberLookup {
                        uid: "peer-5",
                        client_id: 5,
                        directory_row: Some(&inherited_row),
                        channel_group_cleared: false,
                    },
                    group_id: 6,
                    channel_id: 15,
                    kind: GroupKind::Server,
                    enabled: true,
                },
                &mut tools,
            )
            .await
            .unwrap();
        }
        .with_subscriber(subscriber)
        .await;

        let events = captured.lock().unwrap();
        let inherited_debugs: Vec<&CapturedEvent> = events
            .iter()
            .filter(|ev| {
                ev.target == "session"
                    && ev.level == tracing::Level::DEBUG
                    && ev.fields.get("message").map(String::as_str)
                        == Some("member channel group inherited")
            })
            .collect();
        assert_eq!(inherited_debugs.len(), 1);
        assert_eq!(
            inherited_debugs[0]
                .fields
                .get("target_clid")
                .map(String::as_str),
            Some("5")
        );
        assert_eq!(
            inherited_debugs[0]
                .fields
                .get("channel_id")
                .map(String::as_str),
            Some("15")
        );
        assert_eq!(
            inherited_debugs[0]
                .fields
                .get("channel_group_id")
                .map(String::as_str),
            Some("5")
        );
        assert_eq!(
            inherited_debugs[0]
                .fields
                .get("inherited_channel_id")
                .map(String::as_str),
            Some("10")
        );

        let updated_infos: Vec<&CapturedEvent> = events
            .iter()
            .filter(|ev| {
                ev.target == "session"
                    && ev.level == tracing::Level::INFO
                    && ev.fields.get("message").map(String::as_str) == Some("member group updated")
            })
            .collect();
        assert_eq!(updated_infos.len(), 4);

        // Pinning inherited group 5
        assert_eq!(
            updated_infos[0].fields.get("group_id").map(String::as_str),
            Some("5")
        );
        assert_eq!(
            updated_infos[0]
                .fields
                .get("was_inherited")
                .map(String::as_str),
            Some("true")
        );
        assert_eq!(
            updated_infos[0]
                .fields
                .get("inherited_channel_id")
                .map(String::as_str),
            Some("10")
        );

        // Overriding inherited group 5 -> 8
        assert_eq!(
            updated_infos[1].fields.get("group_id").map(String::as_str),
            Some("8")
        );
        assert_eq!(
            updated_infos[1]
                .fields
                .get("was_inherited")
                .map(String::as_str),
            Some("true")
        );
        assert_eq!(
            updated_infos[1]
                .fields
                .get("inherited_channel_id")
                .map(String::as_str),
            Some("10")
        );

        // Replacing direct group 5 -> 8
        assert_eq!(
            updated_infos[2].fields.get("group_id").map(String::as_str),
            Some("8")
        );
        assert_eq!(
            updated_infos[2]
                .fields
                .get("was_inherited")
                .map(String::as_str),
            Some("false")
        );
        assert!(!updated_infos[2].fields.contains_key("inherited_channel_id"));

        // Server group update
        assert_eq!(
            updated_infos[3].fields.get("group_id").map(String::as_str),
            Some("6")
        );
        assert!(!updated_infos[3].fields.contains_key("was_inherited"));
        assert!(!updated_infos[3].fields.contains_key("inherited_channel_id"));
    }

    #[test]
    fn parse_wire_icon_id_handles_u32_negative_i32_and_sign_extended_u64() {
        // Positive u32 and built-in icon IDs.
        assert_eq!(parse_wire_icon_id(Some("300")), 300);
        assert_eq!(parse_wire_icon_id(Some(" 1234567890 ")), 1_234_567_890);
        assert_eq!(parse_wire_icon_id(Some("4294967295")), u32::MAX);

        // Negative i32 CRC32 values cast to unsigned u32.
        assert_eq!(parse_wire_icon_id(Some("-531649261")), 3_763_318_035);
        assert_eq!(parse_wire_icon_id(Some("-2147483648")), 0x8000_0000);
        assert_eq!(parse_wire_icon_id(Some("-1")), u32::MAX);

        // 64-bit sign-extended negative 32-bit CRC32 values.
        assert_eq!(
            parse_wire_icon_id(Some("18446744073177902355")),
            3_763_318_035
        );
        assert_eq!(
            parse_wire_icon_id(Some("18446744071562067968")),
            0x8000_0000
        );
        assert_eq!(parse_wire_icon_id(Some("18446744073709551615")), u32::MAX);

        // Out-of-range, zero, empty, and invalid values fall back to 0.
        assert_eq!(parse_wire_icon_id(Some("4294967296")), 0);
        assert_eq!(parse_wire_icon_id(Some("18446744071562067967")), 0);
        assert_eq!(parse_wire_icon_id(Some("-2147483649")), 0);
        assert_eq!(parse_wire_icon_id(Some("0")), 0);
        assert_eq!(parse_wire_icon_id(Some("")), 0);
        assert_eq!(parse_wire_icon_id(Some("   ")), 0);
        assert_eq!(parse_wire_icon_id(Some("not-a-number")), 0);
        assert_eq!(parse_wire_icon_id(None), 0);
    }
}
