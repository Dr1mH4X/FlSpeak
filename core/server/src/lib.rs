//! 服务器档案与地址解析；是否允许连接由 `proto::client` 在建连目标上检查一次。

use serde::{Deserialize, Serialize};

/// TeamSpeak 语音服务默认端口。
pub const DEFAULT_VOICE_PORT: u16 = 9987;

#[derive(Debug, Clone, PartialEq, Eq, thiserror::Error)]
pub enum AddressError {
    #[error("server address is empty")]
    Empty,

    #[error("invalid server address: {0}")]
    Malformed(String),

    #[error("enter a server hostname or IP: {input}")]
    HostRequired { input: String },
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

/// 用户显式录入的服务器档案。
#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct ServerProfile {
    /// 归一化后的 `host:port`，同时作为档案主键，天然去重。
    pub id: String,
    pub label: String,
    pub host: String,
    pub port: u16,
    /// 用户录入地址时是否显式指定了端口；显式端口跳过 SRV 发现以免被覆盖。
    #[serde(default, skip_serializing_if = "is_false")]
    pub explicit_port: bool,
    #[serde(default)]
    pub server_password: Option<String>,
    #[serde(default)]
    pub default_channel: Option<String>,
    #[serde(default)]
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

fn is_false(value: &bool) -> bool {
    !*value
}

impl ServerProfile {
    /// 是否应视为显式指定端口（兼容旧版未落盘 `explicit_port` 的非默认端口档案）。
    pub fn has_explicit_port(&self) -> bool {
        self.explicit_port || self.port != DEFAULT_VOICE_PORT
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
        let (target, explicit_port) = parse_address_with_port_flag(address)?;
        let id = target.authority();
        if let Some(existing) = self.profiles.iter().find(|profile| profile.id == id) {
            return Ok(existing.clone());
        }
        let profile = ServerProfile {
            id,
            label: label.trim().to_string(),
            host: target.host,
            port: target.port,
            explicit_port,
            ..ServerProfile::default()
        };
        self.profiles.push(profile.clone());
        Ok(profile)
    }

    pub fn require(&self, id: &str) -> Result<&ServerProfile, ServerError> {
        self.profiles
            .iter()
            .find(|profile| profile.id == id)
            .ok_or_else(|| ServerError::NotRegistered(id.to_string()))
    }

    pub fn update(
        &mut self,
        id: &str,
        label: &str,
        address: &str,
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
        for entry in &mut self.profiles {
            if entry.id == id {
                *entry = profile.clone();
                break;
            }
        }
        Ok(profile)
    }

    pub fn remove(&mut self, id: &str) -> bool {
        let before = self.profiles.len();
        self.profiles.retain(|profile| profile.id != id);
        self.profiles.len() != before
    }
}

/// 解析 `host` 或 `host:port`。只接受 IP、域名和 `localhost`，不接受裸昵称。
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
    if host.is_empty() {
        return Err(AddressError::Malformed(trimmed.to_string()));
    }

    // 无点的非 IP 主机名会被 tsclient-rs 当作昵称，去请求官方解析接口。
    if !is_ip_literal(&host) && !host.contains('.') && host != "localhost" {
        return Err(AddressError::HostRequired { input: host });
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
        if host.parse::<std::net::Ipv6Addr>().is_err() {
            return Err(AddressError::Malformed(address.to_string()));
        }
        return Ok((normalize_host(host), port, explicit_port));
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
    fn accepts_ip_domain_and_localhost() {
        assert_eq!(target("127.0.0.1:9987").host, "127.0.0.1");
        assert_eq!(target("127.0.0.1").port, DEFAULT_VOICE_PORT);
        assert_eq!(target("[::1]:9987").host, "::1");
        assert_eq!(target("localhost").host, "localhost");
        assert_eq!(target("ts.example.com").host, "ts.example.com");
        assert_eq!(target("TS.Example.COM.").host, "ts.example.com");
        assert_eq!(target("ts.example.com:10000").port, 10000);
    }

    #[test]
    fn rejects_bare_nickname_and_malformed_addresses() {
        assert_eq!(
            parse_address("my-server"),
            Err(AddressError::HostRequired {
                input: "my-server".into()
            })
        );
        assert_eq!(parse_address("   "), Err(AddressError::Empty));
        for address in [
            "https://ts.example.com",
            "ts.example.com:0",
            "ts.example.com:99999",
            "ts.example.com:abc",
            "[::1",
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

        profile.host = "my-server".to_string();
        assert!(matches!(
            profile.target(),
            Err(AddressError::HostRequired { .. })
        ));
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
        assert!(registry.update(&first.id, "New", "nickname").is_err());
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
}
