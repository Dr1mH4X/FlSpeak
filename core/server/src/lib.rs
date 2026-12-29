//! 服务器档案与地址解析。

use std::fmt;

use serde::{Deserialize, Serialize};

/// TeamSpeak 语音服务默认端口。
pub const DEFAULT_VOICE_PORT: u16 = 9987;

/// TeamSpeak 客户端昵称允许的最短 Unicode 字符数（含）。
pub const CLIENT_NICKNAME_MIN_CHARS: usize = 3;

/// TeamSpeak 客户端昵称允许的最长 Unicode 字符数（含）。
pub const CLIENT_NICKNAME_MAX_CHARS: usize = 30;

#[derive(Debug, Clone, PartialEq, Eq, thiserror::Error)]
pub enum NicknameError {
    #[error(
        "nickname length {len} is outside the allowed {CLIENT_NICKNAME_MIN_CHARS}..={CLIENT_NICKNAME_MAX_CHARS} Unicode characters"
    )]
    InvalidLength { len: usize },
}

/// 校验客户端昵称（按 Unicode 标量字符数，要求 trim 后在 `3..=30` 之间）。
pub fn validate_client_nickname(raw: &str) -> Result<&str, NicknameError> {
    let trimmed = raw.trim();
    let len = trimmed.chars().count();
    if !(CLIENT_NICKNAME_MIN_CHARS..=CLIENT_NICKNAME_MAX_CHARS).contains(&len) {
        return Err(NicknameError::InvalidLength { len });
    }
    Ok(trimmed)
}

#[derive(Debug, Clone, PartialEq, Eq, thiserror::Error)]
pub enum AddressError {
    #[error("server address is empty")]
    Empty,

    #[error("invalid server address: {0}")]
    Malformed(String),
}

#[derive(Debug, Clone, PartialEq, Eq, thiserror::Error)]
pub enum ServerError {
    #[error(transparent)]
    Address(#[from] AddressError),

    #[error("server {0} is not registered locally")]
    NotRegistered(String),

    #[error("server {0} is already registered locally")]
    AlreadyRegistered(String),
}

/// 解析后的连接目标。
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ServerTarget {
    pub host: String,
    pub port: u16,
}

impl ServerTarget {
    pub fn authority(&self) -> String {
        join_host_port(&self.host, self.port)
    }
}

/// 敏感字段的三态更新指令（未修改 / 显式清空 / 覆盖写入）。
#[derive(Clone, Default, PartialEq, Eq)]
pub enum SecretUpdate {
    #[default]
    Unchanged,
    Clear,
    Set(String),
}

impl SecretUpdate {
    /// 是否会改动当前持久化密文。
    pub fn is_mutating(&self) -> bool {
        !matches!(self, Self::Unchanged)
    }

    /// 应用到目标敏感字段；密码必须保留空白字符，令牌类字段按需去除首尾空白。
    pub fn apply_to(&self, slot: &mut Option<String>, trim: bool) {
        match self {
            Self::Unchanged => {}
            Self::Clear => *slot = None,
            Self::Set(raw) => {
                let value = if trim { raw.trim() } else { raw.as_str() };
                if value.is_empty() {
                    *slot = None;
                } else {
                    *slot = Some(value.to_string());
                }
            }
        }
    }
}

impl fmt::Debug for SecretUpdate {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::Unchanged => f.write_str("SecretUpdate::Unchanged"),
            Self::Clear => f.write_str("SecretUpdate::Clear"),
            Self::Set(_) => f.write_str("SecretUpdate::Set([redacted])"),
        }
    }
}

/// 添加或编辑服务器档案时的可选连接选项。
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct ServerProfileOptions {
    /// 建连后进入的默认频道名称、路径或 ID；空白字符串视为清除。
    pub default_channel: Option<String>,
    /// 该服务器绑定的身份 ID；`None` 或空白字符串表示跟随当前激活身份。
    pub identity_id: Option<String>,
    pub server_password: SecretUpdate,
    pub default_channel_password: SecretUpdate,
    pub privilege_key: SecretUpdate,
}

/// 用户显式录入的服务器档案。
#[derive(Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct ServerProfile {
    /// 归一化后的 `host:port`，同时作为档案主键，天然去重。
    pub id: String,
    pub label: String,
    pub host: String,
    pub port: u16,
    /// 用户录入地址时是否显式指定了端口；显式端口跳过 SRV 发现以免被覆盖。
    #[serde(default, skip_serializing_if = "is_false")]
    pub explicit_port: bool,
    /// 建连时优先使用的身份 ID；`None` 表示跟随当前激活身份。
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub identity_id: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub server_password: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub default_channel: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub default_channel_password: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub privilege_key: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub meta_data: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub version: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub platform: Option<String>,
}

impl fmt::Debug for ServerProfile {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        let redact = |opt: &Option<String>| -> &str {
            if opt.as_deref().is_some_and(|v| !v.is_empty()) {
                "[redacted]"
            } else {
                "None"
            }
        };
        f.debug_struct("ServerProfile")
            .field("id", &self.id)
            .field("label", &self.label)
            .field("host", &self.host)
            .field("port", &self.port)
            .field("explicit_port", &self.explicit_port)
            .field("identity_id", &self.identity_id)
            .field("server_password", &redact(&self.server_password))
            .field("default_channel", &self.default_channel)
            .field(
                "default_channel_password",
                &redact(&self.default_channel_password),
            )
            .field("privilege_key", &redact(&self.privilege_key))
            .field("meta_data", &self.meta_data)
            .field("version", &self.version)
            .field("platform", &self.platform)
            .finish()
    }
}

fn is_false(value: &bool) -> bool {
    !*value
}

fn normalize_optional_trimmed(value: Option<String>) -> Option<String> {
    value.and_then(|raw| {
        let trimmed = raw.trim();
        (!trimmed.is_empty()).then(|| trimmed.to_string())
    })
}

impl ServerProfile {
    /// 是否应视为显式指定端口（兼容旧版未落盘 `explicit_port` 的非默认端口档案）。
    pub fn has_explicit_port(&self) -> bool {
        self.explicit_port || self.port != DEFAULT_VOICE_PORT
    }

    pub fn has_server_password(&self) -> bool {
        self.server_password
            .as_deref()
            .is_some_and(|value| !value.is_empty())
    }

    pub fn has_default_channel_password(&self) -> bool {
        self.default_channel_password
            .as_deref()
            .is_some_and(|value| !value.is_empty())
    }

    pub fn has_privilege_key(&self) -> bool {
        self.privilege_key
            .as_deref()
            .is_some_and(|value| !value.trim().is_empty())
    }

    pub fn has_any_secret(&self) -> bool {
        self.has_server_password()
            || self.has_default_channel_password()
            || self.has_privilege_key()
    }

    /// 返回剥离全部敏感凭据后的副本，用于非敏感 `preferences.json` 持久化。
    pub fn stripped_secrets(&self) -> Self {
        let mut copy = self.clone();
        copy.server_password = None;
        copy.default_channel_password = None;
        copy.privilege_key = None;
        copy
    }

    /// 连接前重新解析一次，防止档案文件被外部改写。
    pub fn target(&self) -> Result<ServerTarget, AddressError> {
        let target = parse_address(&join_host_port(&self.host, self.port))?;
        if target.authority() != self.id {
            return Err(AddressError::Malformed(format!(
                "profile ID {} does not match address {}",
                self.id,
                target.authority()
            )));
        }
        Ok(target)
    }
}

/// 显式登记录入的服务器集合。
#[derive(Debug, Default, Clone)]
pub struct ServerRegistry {
    profiles: Vec<ServerProfile>,
}

impl ServerRegistry {
    pub fn new() -> Self {
        Self::default()
    }

    pub fn from_profiles(profiles: Vec<ServerProfile>) -> Self {
        Self { profiles }
    }

    pub fn profiles(&self) -> &[ServerProfile] {
        &self.profiles
    }

    pub fn register(&mut self, label: &str, address: &str) -> Result<ServerProfile, ServerError> {
        self.register_with_options(label, address, ServerProfileOptions::default())
    }

    pub fn register_with_options(
        &mut self,
        label: &str,
        address: &str,
        options: ServerProfileOptions,
    ) -> Result<ServerProfile, ServerError> {
        let (target, explicit_port) = parse_address_with_port_flag(address)?;
        let id = target.authority();
        if let Some(existing) = self.profiles.iter().find(|profile| profile.id == id) {
            return Ok(existing.clone());
        }
        let mut profile = ServerProfile {
            id,
            label: label.trim().to_string(),
            host: target.host,
            port: target.port,
            explicit_port,
            identity_id: normalize_optional_trimmed(options.identity_id),
            default_channel: normalize_optional_trimmed(options.default_channel),
            ..ServerProfile::default()
        };
        options
            .server_password
            .apply_to(&mut profile.server_password, false);
        options
            .default_channel_password
            .apply_to(&mut profile.default_channel_password, false);
        options
            .privilege_key
            .apply_to(&mut profile.privilege_key, true);
        self.profiles.push(profile.clone());
        Ok(profile)
    }

    pub fn require(&self, id: &str) -> Result<&ServerProfile, ServerError> {
        self.profiles
            .iter()
            .find(|profile| profile.id == id)
            .ok_or_else(|| ServerError::NotRegistered(id.to_string()))
    }

    pub fn profile_mut(&mut self, id: &str) -> Option<&mut ServerProfile> {
        self.profiles.iter_mut().find(|profile| profile.id == id)
    }

    pub fn update(
        &mut self,
        id: &str,
        label: &str,
        address: &str,
    ) -> Result<ServerProfile, ServerError> {
        let existing = self.require(id)?;
        let existing_channel = existing.default_channel.clone();
        let existing_identity_id = existing.identity_id.clone();
        self.update_with_options(
            id,
            label,
            address,
            ServerProfileOptions {
                default_channel: existing_channel,
                identity_id: existing_identity_id,
                ..ServerProfileOptions::default()
            },
        )
    }

    pub fn update_with_options(
        &mut self,
        id: &str,
        label: &str,
        address: &str,
        options: ServerProfileOptions,
    ) -> Result<ServerProfile, ServerError> {
        let mut profile = self.require(id)?.clone();
        let (target, explicit_port) = parse_address_with_port_flag(address)?;
        let next_id = target.authority();
        if next_id != id && self.profiles.iter().any(|entry| entry.id == next_id) {
            return Err(ServerError::AlreadyRegistered(next_id));
        }
        profile.id = next_id;
        profile.label = label.trim().to_string();
        profile.host = target.host;
        profile.port = target.port;
        profile.explicit_port = explicit_port;
        profile.identity_id = normalize_optional_trimmed(options.identity_id);
        profile.default_channel = normalize_optional_trimmed(options.default_channel);
        options
            .server_password
            .apply_to(&mut profile.server_password, false);
        options
            .default_channel_password
            .apply_to(&mut profile.default_channel_password, false);
        options
            .privilege_key
            .apply_to(&mut profile.privilege_key, true);
        for entry in &mut self.profiles {
            if entry.id == id {
                *entry = profile.clone();
                break;
            }
        }
        Ok(profile)
    }

    pub fn apply_secret_update(
        &mut self,
        id: &str,
        server_password: &SecretUpdate,
        default_channel_password: &SecretUpdate,
        privilege_key: &SecretUpdate,
    ) -> Result<ServerProfile, ServerError> {
        let profile = self
            .profile_mut(id)
            .ok_or_else(|| ServerError::NotRegistered(id.to_string()))?;
        server_password.apply_to(&mut profile.server_password, false);
        default_channel_password.apply_to(&mut profile.default_channel_password, false);
        privilege_key.apply_to(&mut profile.privilege_key, true);
        Ok(profile.clone())
    }

    /// 档案备注为空时回填给定名称（去首尾空白）；已有非空备注、传入为空或档案不存在时返回 `false`。
    pub fn fill_label_if_empty(&mut self, id: &str, label: &str) -> bool {
        let trimmed = label.trim();
        if trimmed.is_empty() {
            return false;
        }
        let Some(profile) = self.profile_mut(id) else {
            return false;
        };
        if !profile.label.trim().is_empty() {
            return false;
        }
        profile.label = trimmed.to_string();
        true
    }

    /// 将所有绑定了指定身份 ID 的服务器档案解绑为跟随激活身份；有变更时返回 `true`。
    pub fn clear_identity_binding(&mut self, identity_id: &str) -> bool {
        let mut changed = false;
        for profile in &mut self.profiles {
            if profile.identity_id.as_deref() == Some(identity_id) {
                profile.identity_id = None;
                changed = true;
            }
        }
        changed
    }

    pub fn remove(&mut self, id: &str) -> bool {
        let before = self.profiles.len();
        self.profiles.retain(|profile| profile.id != id);
        self.profiles.len() != before
    }
}

/// 解析 `host` 或 `host:port`，接受 IPv4、方括号 IPv6、域名、`localhost` 与服务器裸昵称。
pub fn parse_address(address: &str) -> Result<ServerTarget, AddressError> {
    parse_address_with_port_flag(address).map(|(target, _)| target)
}

/// 解析 `host` 或 `host:port`，同时返回调用方是否显式书写了 `:port`。
pub fn parse_address_with_port_flag(address: &str) -> Result<(ServerTarget, bool), AddressError> {
    let trimmed = address.trim();
    if trimmed.is_empty() {
        return Err(AddressError::Empty);
    }
    if trimmed.contains("://") {
        return Err(AddressError::Malformed(format!(
            "{trimmed} includes a scheme; only host or host:port is accepted"
        )));
    }

    let (host, port, explicit_port) = split_host_port(trimmed)?;
    if host.is_empty()
        || host.chars().any(|c| {
            c.is_whitespace()
                || c.is_control()
                || matches!(c, '/' | '?' | '#' | '@' | '[' | ']' | '\\')
        })
    {
        return Err(AddressError::Malformed(trimmed.to_string()));
    }

    Ok((ServerTarget { host, port }, explicit_port))
}

pub fn is_ip_literal(host: &str) -> bool {
    if host.contains(':') {
        return host.parse::<std::net::Ipv6Addr>().is_ok();
    }
    host.parse::<std::net::Ipv4Addr>().is_ok()
}

/// 小写、去首尾空白与末尾点、去 IPv6 方括号。
pub fn normalize_host(host: &str) -> String {
    let host = host.trim().to_ascii_lowercase();
    let host = host.trim_end_matches('.');
    let host = host.strip_prefix('[').unwrap_or(host);
    let host = host.strip_suffix(']').unwrap_or(host);
    host.to_string()
}

pub fn join_host_port(host: &str, port: u16) -> String {
    if host.contains(':') {
        format!("[{host}]:{port}")
    } else {
        format!("{host}:{port}")
    }
}

fn split_host_port(address: &str) -> Result<(String, u16, bool), AddressError> {
    if let Some(rest) = address.strip_prefix('[') {
        let (host, tail) = rest
            .split_once(']')
            .ok_or_else(|| AddressError::Malformed(address.to_string()))?;
        let (port, explicit_port) = match tail.strip_prefix(':') {
            Some(raw) => (parse_port(raw, address)?, true),
            None if tail.is_empty() => (DEFAULT_VOICE_PORT, false),
            None => return Err(AddressError::Malformed(address.to_string())),
        };
        let ipv6 = host
            .parse::<std::net::Ipv6Addr>()
            .map_err(|_| AddressError::Malformed(address.to_string()))?;
        return Ok((ipv6.to_string(), port, explicit_port));
    }

    match address.rsplit_once(':') {
        Some((host, raw)) => {
            if host.contains(':') {
                return Err(AddressError::Malformed(address.to_string()));
            }
            Ok((normalize_host(host), parse_port(raw, address)?, true))
        }
        None => Ok((normalize_host(address), DEFAULT_VOICE_PORT, false)),
    }
}

fn parse_port(raw: &str, address: &str) -> Result<u16, AddressError> {
    let port = raw
        .parse::<u16>()
        .map_err(|_| AddressError::Malformed(address.to_string()))?;
    if port == 0 {
        return Err(AddressError::Malformed(address.to_string()));
    }
    Ok(port)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn target(address: &str) -> ServerTarget {
        parse_address(address).expect("the address should parse")
    }

    #[test]
    fn accepts_ip_domain_localhost_and_bare_nickname() {
        assert_eq!(target("127.0.0.1:9987").host, "127.0.0.1");
        assert_eq!(target("127.0.0.1").port, DEFAULT_VOICE_PORT);
        assert_eq!(target("[::1]:9987").host, "::1");
        assert_eq!(target("[2001:0DB8::1]:10005").host, "2001:db8::1");
        assert_eq!(target("[2001:0DB8::1]:10005").port, 10005);
        assert_eq!(target("localhost").host, "localhost");
        assert_eq!(target("my-server").host, "my-server");
        assert_eq!(target("my-server").port, DEFAULT_VOICE_PORT);
        assert_eq!(target("ts.example.com").host, "ts.example.com");
        assert_eq!(target("TS.Example.COM.").host, "ts.example.com");
        assert_eq!(target("ts.example.com:10000").port, 10000);
    }

    #[test]
    fn rejects_malformed_addresses() {
        assert_eq!(parse_address("   "), Err(AddressError::Empty));
        for address in [
            "https://ts.example.com",
            "ts.example.com:0",
            "ts.example.com:99999",
            "ts.example.com:abc",
            "[::1",
            "my server",
            "ts.example.com/path",
            "user@ts.example.com",
        ] {
            assert!(
                matches!(parse_address(address), Err(AddressError::Malformed(_))),
                "{address}"
            );
        }
    }

    #[test]
    fn registry_deduplicates_and_requires_profiles() {
        let mut registry = ServerRegistry::new();
        let profile = registry.register("home", "ts.example.com").unwrap();
        assert_eq!(profile.id, "ts.example.com:9987");
        assert_eq!(registry.profiles().len(), 1);
        assert_eq!(registry.require(&profile.id).unwrap().label, "home");
        assert_eq!(registry.register("dup", "ts.example.com").unwrap(), profile);
        assert_eq!(registry.profiles().len(), 1);

        assert!(matches!(
            registry.require("ts.example.com:9999"),
            Err(ServerError::NotRegistered(_))
        ));
        assert!(registry.remove(&profile.id));
        assert!(!registry.remove(&profile.id));
    }

    #[test]
    fn profile_target_reparses_stored_fields() {
        let mut profile = ServerRegistry::new()
            .register("home", "ts.example.com")
            .unwrap();
        assert_eq!(profile.target().unwrap().port, DEFAULT_VOICE_PORT);

        profile.host = "bad host".to_string();
        assert!(matches!(profile.target(), Err(AddressError::Malformed(_))));
    }

    #[test]
    fn editing_rekeys_in_place_and_preserves_connection_options() {
        let mut registry = ServerRegistry::new();
        let original = registry.register("Old", "old.example.com").unwrap();
        registry.profiles[0].server_password = Some("secret".into());
        registry.profiles[0].default_channel = Some("Lobby".into());
        registry.profiles[0].default_channel_password = Some("channel-secret".into());
        registry.profiles[0].privilege_key = Some("token-123".into());
        registry.profiles[0].meta_data = Some("meta".into());
        registry.profiles[0].version = Some("FlSpeak".into());
        registry.profiles[0].platform = Some("macOS".into());
        let updated = registry
            .update(&original.id, " New ", "[::1]:9999")
            .unwrap();
        assert_eq!(updated.id, "[::1]:9999");
        assert_eq!(updated.label, "New");
        assert_eq!(updated.server_password.as_deref(), Some("secret"));
        assert_eq!(updated.default_channel.as_deref(), Some("Lobby"));
        assert_eq!(
            updated.default_channel_password.as_deref(),
            Some("channel-secret")
        );
        assert_eq!(updated.privilege_key.as_deref(), Some("token-123"));
        assert_eq!(updated.meta_data.as_deref(), Some("meta"));
        assert_eq!(updated.version.as_deref(), Some("FlSpeak"));
        assert_eq!(updated.platform.as_deref(), Some("macOS"));
        assert_eq!(registry.profiles(), &[updated]);
        assert!(registry.require(&original.id).is_err());
    }

    #[test]
    fn invalid_or_duplicate_edits_preserve_both_profiles() {
        let mut registry = ServerRegistry::new();
        let first = registry.register("First", "a.example.com").unwrap();
        registry.register("Second", "b.example.com").unwrap();
        let before = registry.profiles().to_vec();
        assert!(matches!(
            registry.update(&first.id, "New", "b.example.com"),
            Err(ServerError::AlreadyRegistered(_))
        ));
        assert!(
            registry
                .update(&first.id, "New", "https://bad.example.com")
                .is_err()
        );
        assert_eq!(registry.profiles(), before);
    }

    #[test]
    fn normalize_host_strips_all_trailing_dots_and_brackets() {
        assert_eq!(normalize_host("LOCALHOST."), "localhost");
        assert_eq!(normalize_host("localhost.."), "localhost");
        assert_eq!(normalize_host("router.lan..."), "router.lan");
        assert_eq!(normalize_host("[::1]."), "::1");
        assert_eq!(normalize_host("."), "");
        assert_eq!(normalize_host("..."), "");
    }

    #[test]
    fn explicit_port_tracks_user_input_and_preserves_legacy_non_default_ports() {
        let mut registry = ServerRegistry::new();
        let implicit = registry.register("SRV", "ts.example.com").unwrap();
        assert!(!implicit.explicit_port);
        assert!(!implicit.has_explicit_port());

        let explicit_default = registry.register("Pinned", "pin.example.com:9987").unwrap();
        assert!(explicit_default.explicit_port);
        assert!(explicit_default.has_explicit_port());

        let explicit_custom = registry
            .register("Custom", "custom.example.com:10005")
            .unwrap();
        assert!(explicit_custom.explicit_port);
        assert!(explicit_custom.has_explicit_port());

        let updated = registry
            .update(&implicit.id, "SRV Pinned", "ts.example.com:9987")
            .unwrap();
        assert!(updated.explicit_port);
        assert!(updated.has_explicit_port());

        // 旧版档案未包含 explicit_port 字段：非默认端口仍视作显式端口，默认端口沿用 SRV。
        let legacy_custom = ServerProfile {
            id: "legacy.example.com:10005".into(),
            label: "Legacy".into(),
            host: "legacy.example.com".into(),
            port: 10005,
            explicit_port: false,
            ..ServerProfile::default()
        };
        assert!(!legacy_custom.explicit_port);
        assert!(legacy_custom.has_explicit_port());

        let legacy_default = ServerProfile {
            id: "legacy.example.com:9987".into(),
            label: "Legacy".into(),
            host: "legacy.example.com".into(),
            port: DEFAULT_VOICE_PORT,
            explicit_port: false,
            ..ServerProfile::default()
        };
        assert!(!legacy_default.explicit_port);
        assert!(!legacy_default.has_explicit_port());
    }

    #[test]
    fn debug_redacts_secrets_and_tri_state_updates_preserve_password_spaces() {
        let mut registry = ServerRegistry::new();
        let created = registry
            .register_with_options(
                "Clan",
                "clan.example.com",
                ServerProfileOptions {
                    default_channel: Some("  Lobby/Room 1  ".into()),
                    identity_id: Some("  work-id  ".into()),
                    server_password: SecretUpdate::Set("  lead and trail  ".into()),
                    default_channel_password: SecretUpdate::Set("ch-pass".into()),
                    privilege_key: SecretUpdate::Set("  TOKEN-XYZ  ".into()),
                },
            )
            .unwrap();
        assert_eq!(created.default_channel.as_deref(), Some("Lobby/Room 1"));
        assert_eq!(created.identity_id.as_deref(), Some("work-id"));
        assert_eq!(
            created.server_password.as_deref(),
            Some("  lead and trail  ")
        );
        assert_eq!(created.default_channel_password.as_deref(), Some("ch-pass"));
        assert_eq!(created.privilege_key.as_deref(), Some("TOKEN-XYZ"));
        assert!(created.has_server_password());
        assert!(created.has_default_channel_password());
        assert!(created.has_privilege_key());
        assert!(created.has_any_secret());

        let debug = format!("{created:?}");
        assert!(!debug.contains("lead and trail"));
        assert!(!debug.contains("ch-pass"));
        assert!(!debug.contains("TOKEN-XYZ"));
        assert!(debug.contains("work-id"));
        assert!(debug.contains("[redacted]"));
        assert!(format!("{:?}", SecretUpdate::Set("top-secret".into())).contains("[redacted]"));

        let stripped = created.stripped_secrets();
        assert!(!stripped.has_any_secret());
        assert_eq!(stripped.default_channel.as_deref(), Some("Lobby/Room 1"));
        assert_eq!(stripped.identity_id.as_deref(), Some("work-id"));

        let updated = registry
            .update_with_options(
                &created.id,
                "Clan",
                "clan.example.com",
                ServerProfileOptions {
                    default_channel: Some("   ".into()),
                    identity_id: Some("   ".into()),
                    server_password: SecretUpdate::Unchanged,
                    default_channel_password: SecretUpdate::Clear,
                    privilege_key: SecretUpdate::Set("NEW-KEY".into()),
                },
            )
            .unwrap();
        assert_eq!(updated.default_channel, None);
        assert_eq!(updated.identity_id, None);
        assert_eq!(
            updated.server_password.as_deref(),
            Some("  lead and trail  ")
        );
        assert_eq!(updated.default_channel_password, None);
        assert_eq!(updated.privilege_key.as_deref(), Some("NEW-KEY"));
    }

    #[test]
    fn fill_label_if_empty_populates_only_blank_labels_and_trims_input() {
        let mut registry = ServerRegistry::new();
        let blank = registry.register("   ", "ts.example.com").unwrap();
        let labeled = registry.register("Custom", "guild.example.com").unwrap();
        assert!(blank.label.is_empty());

        assert!(!registry.fill_label_if_empty(&blank.id, "   "));
        assert!(registry.require(&blank.id).unwrap().label.is_empty());

        assert!(registry.fill_label_if_empty(&blank.id, "  Virtual Hall  "));
        assert_eq!(registry.require(&blank.id).unwrap().label, "Virtual Hall");

        assert!(!registry.fill_label_if_empty(&blank.id, "Another Name"));
        assert_eq!(registry.require(&blank.id).unwrap().label, "Virtual Hall");

        assert!(!registry.fill_label_if_empty(&labeled.id, "Override"));
        assert_eq!(registry.require(&labeled.id).unwrap().label, "Custom");

        assert!(!registry.fill_label_if_empty("missing:9987", "Ghost"));
    }

    #[test]
    fn validates_client_nickname_by_unicode_char_bounds() {
        let cjk = "\u{6d4b}";
        let two_cjk = "\u{6d4b}\u{8bd5}";
        let three_cjk = "\u{6d4b}\u{8bd5}\u{540d}";
        for bad in [
            "",
            "   ",
            "a",
            "ab",
            "  ab  ",
            cjk,
            two_cjk,
            "😀",
            "😀😀",
            &"a".repeat(31),
            &cjk.repeat(31),
            &"😀".repeat(31),
        ] {
            assert!(
                matches!(
                    validate_client_nickname(bad),
                    Err(NicknameError::InvalidLength { .. })
                ),
                "expected invalid nickname length for {bad:?}"
            );
        }

        assert_eq!(validate_client_nickname("  abc  ").unwrap(), "abc");
        assert_eq!(validate_client_nickname(three_cjk).unwrap(), three_cjk);
        assert_eq!(validate_client_nickname("😀😀😀").unwrap(), "😀😀😀");
        let ten_cjk = cjk.repeat(10);
        assert_eq!(validate_client_nickname(&ten_cjk).unwrap(), ten_cjk);
        let eleven_cjk = cjk.repeat(11);
        assert_eq!(validate_client_nickname(&eleven_cjk).unwrap(), eleven_cjk);
        let thirty_ascii = "a".repeat(30);
        assert_eq!(
            validate_client_nickname(&thirty_ascii).unwrap(),
            thirty_ascii
        );
        let thirty_cjk = cjk.repeat(30);
        assert_eq!(thirty_cjk.len(), 90);
        assert_eq!(validate_client_nickname(&thirty_cjk).unwrap(), thirty_cjk);
        let thirty_emoji = "😀".repeat(30);
        assert_eq!(
            validate_client_nickname(&thirty_emoji).unwrap(),
            thirty_emoji
        );
    }

    #[test]
    fn identity_binding_preserves_across_update_and_clears_matching_profiles() {
        let mut registry = ServerRegistry::new();
        let bound_a = registry
            .register_with_options(
                "Alpha",
                "a.example.com",
                ServerProfileOptions {
                    identity_id: Some("  id-alpha  ".into()),
                    ..ServerProfileOptions::default()
                },
            )
            .unwrap();
        let bound_b = registry
            .register_with_options(
                "Beta",
                "b.example.com",
                ServerProfileOptions {
                    identity_id: Some("id-beta".into()),
                    ..ServerProfileOptions::default()
                },
            )
            .unwrap();
        let unbound = registry
            .register_with_options(
                "Gamma",
                "c.example.com",
                ServerProfileOptions {
                    identity_id: Some("   ".into()),
                    ..ServerProfileOptions::default()
                },
            )
            .unwrap();

        assert_eq!(bound_a.identity_id.as_deref(), Some("id-alpha"));
        assert_eq!(bound_b.identity_id.as_deref(), Some("id-beta"));
        assert_eq!(unbound.identity_id, None);

        // Plain update() must preserve identity_id.
        let renamed_a = registry
            .update(&bound_a.id, "Alpha Renamed", "a2.example.com")
            .unwrap();
        assert_eq!(renamed_a.identity_id.as_deref(), Some("id-alpha"));

        // clear_identity_binding clears only matching profiles.
        assert!(!registry.clear_identity_binding("id-missing"));
        assert!(registry.clear_identity_binding("id-alpha"));
        assert!(!registry.clear_identity_binding("id-alpha"));
        assert_eq!(registry.require(&renamed_a.id).unwrap().identity_id, None);
        assert_eq!(
            registry
                .require(&bound_b.id)
                .unwrap()
                .identity_id
                .as_deref(),
            Some("id-beta")
        );
    }
}
