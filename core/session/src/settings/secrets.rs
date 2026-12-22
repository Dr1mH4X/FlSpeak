//! 跨平台加密凭据存储：由 Rust 独占服务器密码、默认频道密码、待兑换权限密钥与图片上传凭据的持久化。
//!
//! - Windows / iOS / 具备签名 entitlement 的 macOS：系统钥匙串仅保存一把 32 字节主密钥，启动时读取一次并用 AES-256-GCM 加解密 `secrets.enc`（`FLS1` 魔数）；Apple 平台使用 Data Protection Keychain。
//! - macOS ad-hoc 签名构建（Data Protection Keychain 返回 `-34018`）：跳过旧版登录钥匙串，在 App Sandbox 目录内使用独立 `0600` 文件 `secrets.json`；若发现旧版 `secrets.enc` 则尝试一次性迁移并归档清理。
//! - Android：通过 Kotlin Android Keystore JNI 桥接包装 32 字节主密钥，包装后的主密钥直接写入 `secrets.enc` 文件头（`FLSA` 魔数）。
//! - Linux：跳过系统钥匙串，使用独立文件名 `secrets.json` 做 `0600` 原子写入；启用 `Keychain` 驱动的平台严禁将 `secrets.enc` 解析为明文。
//! - 读取钥匙串或解密失败时进入显式 `Locked` 状态：阻断一切凭据写入以保护原文件，仅支持显式归档 `.bak` 后重建主密钥解锁。

use std::collections::BTreeMap;
use std::fmt;
use std::path::{Path, PathBuf};
use std::sync::{Arc, OnceLock};
use std::time::{SystemTime, UNIX_EPOCH};

#[cfg(any(
    target_os = "macos",
    target_os = "ios",
    target_os = "windows",
    target_os = "android",
    test
))]
use ring::aead::{AES_256_GCM, Aad, LessSafeKey, Nonce, UnboundKey};
#[cfg(any(
    target_os = "macos",
    target_os = "ios",
    target_os = "windows",
    target_os = "android",
    test
))]
use ring::rand::{SecureRandom, SystemRandom};
use serde::{Deserialize, Serialize};
use zeroize::Zeroizing;

pub const ENCRYPTED_SECRETS_FILE: &str = "secrets.enc";
pub const LINUX_PLAIN_SECRETS_FILE: &str = "secrets.json";

#[cfg(any(target_os = "macos", target_os = "ios", target_os = "windows", test))]
const MAGIC_KEYCHAIN: &[u8; 4] = b"FLS1";
#[cfg(any(target_os = "android", test))]
const MAGIC_ANDROID: &[u8; 4] = b"FLSA";
const MASTER_KEY_LEN: usize = 32;
#[cfg(any(
    target_os = "macos",
    target_os = "ios",
    target_os = "windows",
    target_os = "android",
    test
))]
const NONCE_LEN: usize = 12;
#[cfg(any(target_os = "android", test))]
const MAX_WRAPPED_KEY_LEN: usize = 4096;
const PLAIN_SCHEMA_VERSION: u32 = 1;

#[cfg(all(any(target_os = "macos", target_os = "ios"), not(test)))]
const APPLE_KEYCHAIN_SERVICE: &str = "com.dr1mh4x.flspeak";
#[cfg(all(any(target_os = "macos", target_os = "ios"), not(test)))]
const APPLE_KEYCHAIN_ACCOUNT: &str = "secrets-master-key-v1";
#[cfg(all(any(target_os = "macos", target_os = "ios"), not(test)))]
const ERR_SEC_ITEM_NOT_FOUND: i32 = -25300;

#[cfg(all(target_os = "windows", not(test)))]
const WINDOWS_CRED_TARGET: &str = "FlSpeak/secrets-master-key-v1";
#[cfg(all(target_os = "windows", not(test)))]
const WINDOWS_CRED_USER: &str = "FlSpeak";

/// 单台服务器的敏感连接凭据，仅驻留 Rust 内存与本地受保护存储。
#[derive(Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ServerSecrets {
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub server_password: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub default_channel_password: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub privilege_key: Option<String>,
}

impl ServerSecrets {
    pub fn is_empty(&self) -> bool {
        self.server_password.as_deref().is_none_or(str::is_empty)
            && self
                .default_channel_password
                .as_deref()
                .is_none_or(str::is_empty)
            && self
                .privilege_key
                .as_deref()
                .is_none_or(|v| v.trim().is_empty())
    }

    pub fn from_profile(profile: &server::ServerProfile) -> Self {
        Self {
            server_password: profile.server_password.clone().filter(|v| !v.is_empty()),
            default_channel_password: profile
                .default_channel_password
                .clone()
                .filter(|v| !v.is_empty()),
            privilege_key: profile
                .privilege_key
                .as_deref()
                .map(str::trim)
                .filter(|v| !v.is_empty())
                .map(str::to_string),
        }
    }

    pub fn apply_to_profile(&self, profile: &mut server::ServerProfile) {
        profile.server_password = self.server_password.clone().filter(|v| !v.is_empty());
        profile.default_channel_password = self
            .default_channel_password
            .clone()
            .filter(|v| !v.is_empty());
        profile.privilege_key = self
            .privilege_key
            .as_deref()
            .map(str::trim)
            .filter(|v| !v.is_empty())
            .map(str::to_string);
    }
}

impl fmt::Debug for ServerSecrets {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        let mark = |opt: &Option<String>| {
            if opt.as_deref().is_some_and(|v| !v.is_empty()) {
                "[redacted]"
            } else {
                "None"
            }
        };
        f.debug_struct("ServerSecrets")
            .field("server_password", &mark(&self.server_password))
            .field(
                "default_channel_password",
                &mark(&self.default_channel_password),
            )
            .field("privilege_key", &mark(&self.privilege_key))
            .finish()
    }
}

/// 聊天图片上传敏感凭据（云图床兑换码与自定义 HTTP PUT Bearer token）。
#[derive(Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(default, rename_all = "camelCase")]
pub struct ImageHostSecrets {
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub cloud_cdk: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub http_put_token: Option<String>,
}

impl ImageHostSecrets {
    pub fn normalize(&mut self) {
        self.cloud_cdk = self
            .cloud_cdk
            .take()
            .map(|v| v.trim().to_string())
            .filter(|v| !v.is_empty());
        self.http_put_token = self
            .http_put_token
            .take()
            .map(|v| v.trim().to_string())
            .filter(|v| !v.is_empty());
    }

    pub fn normalized(mut self) -> Self {
        self.normalize();
        self
    }

    pub fn is_empty(&self) -> bool {
        self.cloud_cdk
            .as_deref()
            .is_none_or(|v| v.trim().is_empty())
            && self
                .http_put_token
                .as_deref()
                .is_none_or(|v| v.trim().is_empty())
    }
}

impl fmt::Debug for ImageHostSecrets {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        let mark = |opt: &Option<String>| {
            if opt.as_deref().is_some_and(|v| !v.is_empty()) {
                "[redacted]"
            } else {
                "None"
            }
        };
        f.debug_struct("ImageHostSecrets")
            .field("cloud_cdk", &mark(&self.cloud_cdk))
            .field("http_put_token", &mark(&self.http_put_token))
            .finish()
    }
}

#[derive(Debug, Clone, PartialEq, Eq, thiserror::Error)]
pub enum SecretStoreError {
    #[error("local secret store is locked: {0}")]
    Locked(String),
    #[error("keychain operation failed: {0}")]
    Keychain(String),
    #[error("secret encryption or decryption failed: {0}")]
    Crypto(String),
    #[error("invalid secret store format: {0}")]
    InvalidFormat(String),
    #[error("secret store I/O failed: {0}")]
    Io(String),
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum SecretStoreStatus {
    Unlocked,
    Locked { reason: String },
}

#[derive(Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
struct SecretPayload {
    #[serde(default = "plain_schema_version")]
    version: u32,
    #[serde(default)]
    servers: BTreeMap<String, ServerSecrets>,
    #[serde(default, skip_serializing_if = "ImageHostSecrets::is_empty")]
    image_host: ImageHostSecrets,
}

impl SecretPayload {
    fn normalized(mut self) -> Self {
        self.version = PLAIN_SCHEMA_VERSION;
        self.servers = prune_empty(self.servers);
        self.image_host.normalize();
        self
    }

    fn is_empty(&self) -> bool {
        self.servers.is_empty() && self.image_host.is_empty()
    }
}

fn plain_schema_version() -> u32 {
    PLAIN_SCHEMA_VERSION
}

/// 桌面与 iOS 系统钥匙串主密钥存储抽象（测试可注入内存桩）。
pub trait KeychainProvider: Send + Sync {
    fn load_master_key(&self) -> Result<Option<Zeroizing<[u8; MASTER_KEY_LEN]>>, String>;
    fn store_master_key(&self, key: &[u8; MASTER_KEY_LEN]) -> Result<(), String>;
    fn delete_master_key(&self) -> Result<(), String>;
}

#[cfg(any(target_os = "macos", test))]
type KeychainProbeResult = Result<Option<Zeroizing<[u8; MASTER_KEY_LEN]>>, (Option<i32>, String)>;

/// Android Keystore 包装/解包主密钥抽象（由 `flspeak_ffi` 经 JNI 绑定 Kotlin 实现）。
pub trait KeyWrapProvider: Send + Sync {
    fn encrypt(&self, plaintext: &[u8]) -> Result<Vec<u8>, String>;
    fn decrypt(&self, ciphertext: &[u8]) -> Result<Vec<u8>, String>;
    fn reset_key(&self) -> Result<(), String> {
        Ok(())
    }
}

static ANDROID_KEY_WRAP: OnceLock<Arc<dyn KeyWrapProvider>> = OnceLock::new();

/// 注册 Android Keystore JNI 桥接实现，应在初始化设置存储前调用一次。
pub fn register_android_keystore_bridge(provider: Arc<dyn KeyWrapProvider>) {
    let _ = ANDROID_KEY_WRAP.set(provider);
}

pub(crate) enum SecretDriver {
    #[cfg(any(target_os = "macos", target_os = "ios", target_os = "windows", test))]
    Keychain {
        provider: Arc<dyn KeychainProvider>,
        cached_key: Option<Zeroizing<[u8; MASTER_KEY_LEN]>>,
    },
    #[cfg(any(target_os = "android", test))]
    AndroidWrapped {
        provider: Arc<dyn KeyWrapProvider>,
        cached_key: Option<(Zeroizing<[u8; MASTER_KEY_LEN]>, Vec<u8>)>,
    },
    #[cfg(any(
        target_os = "macos",
        target_os = "linux",
        not(any(target_os = "ios", target_os = "windows", target_os = "android")),
        test
    ))]
    LocalFile0600,
}

impl SecretDriver {
    #[cfg(any(not(target_os = "macos"), test))]
    pub(crate) fn for_current_platform() -> Self {
        #[cfg(test)]
        {
            #[cfg(target_os = "linux")]
            {
                Self::LocalFile0600
            }
            #[cfg(not(target_os = "linux"))]
            {
                Self::Keychain {
                    provider: Arc::new(InMemoryKeychain::default()),
                    cached_key: None,
                }
            }
        }
        #[cfg(not(test))]
        {
            #[cfg(target_os = "ios")]
            {
                Self::Keychain {
                    provider: Arc::new(AppleKeychainProvider),
                    cached_key: None,
                }
            }
            #[cfg(target_os = "windows")]
            {
                Self::Keychain {
                    provider: Arc::new(WindowsCredentialProvider),
                    cached_key: None,
                }
            }
            #[cfg(target_os = "android")]
            {
                let provider: Arc<dyn KeyWrapProvider> = ANDROID_KEY_WRAP
                    .get()
                    .cloned()
                    .unwrap_or_else(|| Arc::new(UnregisteredAndroidKeyWrap));
                Self::AndroidWrapped {
                    provider,
                    cached_key: None,
                }
            }
            #[cfg(target_os = "linux")]
            {
                Self::LocalFile0600
            }
            #[cfg(not(any(
                target_os = "macos",
                target_os = "ios",
                target_os = "windows",
                target_os = "android",
                target_os = "linux"
            )))]
            {
                Self::LocalFile0600
            }
        }
    }

    fn file_name(&self) -> &'static str {
        match self {
            #[cfg(any(target_os = "macos", target_os = "ios", target_os = "windows", test))]
            Self::Keychain { .. } => ENCRYPTED_SECRETS_FILE,
            #[cfg(any(target_os = "android", test))]
            Self::AndroidWrapped { .. } => ENCRYPTED_SECRETS_FILE,
            #[cfg(any(
                target_os = "macos",
                target_os = "linux",
                not(any(target_os = "ios", target_os = "windows", target_os = "android")),
                test
            ))]
            Self::LocalFile0600 => LINUX_PLAIN_SECRETS_FILE,
        }
    }
}

/// 本地凭据库管理器，持有当前解锁状态与内存解密副本。
pub struct SecretStore {
    dir: PathBuf,
    driver: SecretDriver,
    status: SecretStoreStatus,
    secrets: BTreeMap<String, ServerSecrets>,
    image_host: ImageHostSecrets,
}

impl SecretStore {
    pub(crate) fn open_for_current_platform(dir: PathBuf) -> Self {
        #[cfg(all(target_os = "macos", not(test)))]
        {
            let dp_provider: Arc<dyn KeychainProvider> = Arc::new(AppleKeychainProvider);
            let legacy_provider: Arc<dyn KeychainProvider> = Arc::new(AppleLegacyKeychainProvider);
            let dp_probe = if has_data_protection_keychain_entitlement() {
                AppleKeychainProvider::load_master_key_with_status()
            } else {
                Err((
                    Some(ERR_SEC_MISSING_ENTITLEMENT_VALUE),
                    "process lacks macOS Data Protection Keychain entitlement".to_string(),
                ))
            };
            Self::open_macos_with_probe(dir, dp_provider, dp_probe, legacy_provider)
        }
        #[cfg(any(not(target_os = "macos"), test))]
        {
            Self::open(dir, SecretDriver::for_current_platform())
        }
    }

    #[cfg(any(target_os = "macos", test))]
    pub(crate) fn open_macos_with_probe(
        dir: PathBuf,
        dp_provider: Arc<dyn KeychainProvider>,
        dp_probe: KeychainProbeResult,
        legacy_provider: Arc<dyn KeychainProvider>,
    ) -> Self {
        match dp_probe {
            Ok(cached_key) => {
                let enc_path = dir.join(ENCRYPTED_SECRETS_FILE);
                let plain_path = dir.join(LINUX_PLAIN_SECRETS_FILE);
                let mut driver = SecretDriver::Keychain {
                    provider: dp_provider,
                    cached_key,
                };
                if !enc_path.exists() && plain_path.exists() {
                    let mut plain_driver = SecretDriver::LocalFile0600;
                    match read_and_decode(&plain_path, &mut plain_driver) {
                        Ok(payload) => match encode_payload(&payload, &mut driver)
                            .and_then(|encoded| write_atomic_0600(&enc_path, &encoded))
                            .and_then(|()| read_and_decode(&enc_path, &mut driver))
                        {
                            Ok(verified) if verified == payload => {
                                let _ = std::fs::remove_file(&plain_path);
                                tracing::info!(
                                    target: "session",
                                    "migrated sandbox secrets.json into Data Protection Keychain secrets.enc"
                                );
                                return Self {
                                    dir,
                                    driver,
                                    status: SecretStoreStatus::Unlocked,
                                    secrets: verified.servers,
                                    image_host: verified.image_host,
                                };
                            }
                            Ok(_) => {
                                tracing::warn!(
                                    target: "session",
                                    "verification mismatch migrating secrets.json to secrets.enc; keeping secrets.json"
                                );
                            }
                            Err(err) => {
                                tracing::warn!(
                                    target: "session",
                                    error = %err,
                                    "failed to migrate secrets.json into Data Protection Keychain; keeping secrets.json"
                                );
                            }
                        },
                        Err(err) => {
                            tracing::warn!(
                                target: "session",
                                error = %err,
                                "failed to read secrets.json for Data Protection Keychain upgrade"
                            );
                        }
                    }
                    let _ = std::fs::remove_file(&enc_path);
                }
                Self::open(dir, driver)
            }
            Err((code, _reason)) if code == Some(ERR_SEC_MISSING_ENTITLEMENT_VALUE) => {
                let enc_path = dir.join(ENCRYPTED_SECRETS_FILE);
                let plain_path = dir.join(LINUX_PLAIN_SECRETS_FILE);
                if plain_path.exists() || !enc_path.exists() {
                    return Self::open(dir, SecretDriver::LocalFile0600);
                }
                let mut legacy_driver = SecretDriver::Keychain {
                    provider: Arc::clone(&legacy_provider),
                    cached_key: None,
                };
                match read_and_decode(&enc_path, &mut legacy_driver) {
                    Ok(payload) => {
                        let mut file_driver = SecretDriver::LocalFile0600;
                        match encode_payload(&payload, &mut file_driver)
                            .and_then(|encoded| write_atomic_0600(&plain_path, &encoded))
                            .and_then(|()| read_and_decode(&plain_path, &mut file_driver))
                        {
                            Ok(verified) if verified == payload => {
                                let _ = std::fs::remove_file(&enc_path);
                                if let Err(err) = legacy_provider.delete_master_key() {
                                    tracing::warn!(
                                        target: "session",
                                        error = %err,
                                        "failed to remove migrated legacy keychain master key"
                                    );
                                }
                                tracing::info!(
                                    target: "session",
                                    "migrated legacy macOS secrets.enc into sandbox 0600 secrets.json"
                                );
                                Self {
                                    dir,
                                    driver: file_driver,
                                    status: SecretStoreStatus::Unlocked,
                                    secrets: verified.servers,
                                    image_host: verified.image_host,
                                }
                            }
                            Ok(_) => Self {
                                dir,
                                driver: file_driver,
                                status: SecretStoreStatus::Locked {
                                    reason: "legacy secret migration verification mismatch"
                                        .to_string(),
                                },
                                secrets: BTreeMap::new(),
                                image_host: ImageHostSecrets::default(),
                            },
                            Err(err) => Self {
                                dir,
                                driver: file_driver,
                                status: SecretStoreStatus::Locked {
                                    reason: err.to_string(),
                                },
                                secrets: BTreeMap::new(),
                                image_host: ImageHostSecrets::default(),
                            },
                        }
                    }
                    Err(err) => {
                        tracing::warn!(
                            target: "session",
                            error = %err,
                            "failed to migrate legacy macOS secrets.enc; preserving original file in locked state"
                        );
                        Self {
                            dir,
                            driver: SecretDriver::LocalFile0600,
                            status: SecretStoreStatus::Locked {
                                reason: err.to_string(),
                            },
                            secrets: BTreeMap::new(),
                            image_host: ImageHostSecrets::default(),
                        }
                    }
                }
            }
            Err((_, reason)) => {
                tracing::warn!(
                    target: "session",
                    error = %reason,
                    "failed to access macOS Data Protection Keychain; locking secret store"
                );
                Self {
                    dir,
                    driver: SecretDriver::Keychain {
                        provider: dp_provider,
                        cached_key: None,
                    },
                    status: SecretStoreStatus::Locked { reason },
                    secrets: BTreeMap::new(),
                    image_host: ImageHostSecrets::default(),
                }
            }
        }
    }

    pub(crate) fn open(dir: PathBuf, mut driver: SecretDriver) -> Self {
        let path = dir.join(driver.file_name());
        if path.exists() {
            match read_and_decode(&path, &mut driver) {
                Ok(payload) => Self {
                    dir,
                    driver,
                    status: SecretStoreStatus::Unlocked,
                    secrets: payload.servers,
                    image_host: payload.image_host,
                },
                Err(err) => {
                    tracing::warn!(
                        target: "session",
                        error = %err,
                        path = %path.display(),
                        "failed to unlock local secret store; preserving existing file in locked state"
                    );
                    Self {
                        dir,
                        driver,
                        status: SecretStoreStatus::Locked {
                            reason: err.to_string(),
                        },
                        secrets: BTreeMap::new(),
                        image_host: ImageHostSecrets::default(),
                    }
                }
            }
        } else {
            // 文件尚未创建时，钥匙串平台在启动时先读一次主密钥以验证钥匙串可用并预热缓存。
            match &mut driver {
                #[cfg(any(target_os = "macos", target_os = "ios", target_os = "windows", test))]
                SecretDriver::Keychain {
                    provider,
                    cached_key,
                } if cached_key.is_none() => match provider.load_master_key() {
                    Ok(Some(key)) => *cached_key = Some(key),
                    Ok(None) => {}
                    Err(reason) => {
                        tracing::warn!(
                            target: "session",
                            error = %reason,
                            "failed to access OS keychain on startup; locking secret store"
                        );
                        return Self {
                            dir,
                            driver,
                            status: SecretStoreStatus::Locked { reason },
                            secrets: BTreeMap::new(),
                            image_host: ImageHostSecrets::default(),
                        };
                    }
                },
                #[allow(unreachable_patterns)]
                _ => {}
            }
            Self {
                dir,
                driver,
                status: SecretStoreStatus::Unlocked,
                secrets: BTreeMap::new(),
                image_host: ImageHostSecrets::default(),
            }
        }
    }

    pub fn file_path(&self) -> PathBuf {
        self.dir.join(self.driver.file_name())
    }

    pub fn is_locked(&self) -> bool {
        matches!(self.status, SecretStoreStatus::Locked { .. })
    }

    pub fn lock_reason(&self) -> Option<&str> {
        match &self.status {
            SecretStoreStatus::Unlocked => None,
            SecretStoreStatus::Locked { reason } => Some(reason.as_str()),
        }
    }

    pub fn get(&self, server_id: &str) -> Option<&ServerSecrets> {
        self.secrets.get(server_id)
    }

    pub fn all(&self) -> &BTreeMap<String, ServerSecrets> {
        &self.secrets
    }

    pub fn image_host(&self) -> &ImageHostSecrets {
        &self.image_host
    }

    fn write_and_verify(&mut self, payload: &SecretPayload) -> Result<(), SecretStoreError> {
        let path = self.file_path();
        let encoded = encode_payload(payload, &mut self.driver).inspect_err(|err| {
            tracing::warn!(
                target: "session",
                error = %err,
                "failed to encode secret store payload"
            );
        })?;
        write_atomic_0600(&path, &encoded)?;

        // 写盘后立即读回校验解密完整性，确保调用方（尤其是旧明文迁移）可安全擦除源明文。
        let verified = read_and_decode(&path, &mut self.driver).inspect_err(|err| {
            tracing::warn!(
                target: "session",
                error = %err,
                path = %path.display(),
                "failed to read back secret store after write"
            );
        })?;
        if verified != *payload {
            tracing::warn!(
                target: "session",
                path = %path.display(),
                "secret store verification mismatch after write"
            );
            return Err(SecretStoreError::Crypto(
                "secret store verification mismatch after write".to_string(),
            ));
        }
        Ok(())
    }

    /// 原子替换全部服务器凭据（保留图片上传凭据）并在返回前读回校验；若处于 `Locked` 状态则立即阻断写入。
    pub fn replace_all(
        &mut self,
        next: BTreeMap<String, ServerSecrets>,
    ) -> Result<(), SecretStoreError> {
        if let SecretStoreStatus::Locked { reason } = &self.status {
            return Err(SecretStoreError::Locked(reason.clone()));
        }

        let cleaned = prune_empty(next);
        let path = self.file_path();
        if cleaned == self.secrets
            && (!cleaned.is_empty() || !self.image_host.is_empty() || !path.exists())
        {
            return Ok(());
        }

        let payload = SecretPayload {
            version: PLAIN_SCHEMA_VERSION,
            servers: cleaned,
            image_host: self.image_host.clone(),
        }
        .normalized();
        self.write_and_verify(&payload)?;
        self.secrets = payload.servers;
        self.image_host = payload.image_host;
        Ok(())
    }

    /// 原子替换图片上传凭据（保留服务器凭据）并在返回前读回校验；若处于 `Locked` 状态则立即阻断写入。
    pub fn set_image_host(&mut self, next: ImageHostSecrets) -> Result<(), SecretStoreError> {
        if let SecretStoreStatus::Locked { reason } = &self.status {
            return Err(SecretStoreError::Locked(reason.clone()));
        }

        let normalized = next.normalized();
        let path = self.file_path();
        if normalized == self.image_host
            && (!normalized.is_empty() || !self.secrets.is_empty() || !path.exists())
        {
            return Ok(());
        }

        let payload = SecretPayload {
            version: PLAIN_SCHEMA_VERSION,
            servers: self.secrets.clone(),
            image_host: normalized,
        }
        .normalized();
        self.write_and_verify(&payload)?;
        self.secrets = payload.servers;
        self.image_host = payload.image_host;
        Ok(())
    }

    /// 将旧版 `preferences.json` 残余明文迁入受保护存储，写盘校验成功后才返回 `Ok`。
    pub fn migrate_legacy_secrets(
        &mut self,
        legacy: BTreeMap<String, ServerSecrets>,
    ) -> Result<(), SecretStoreError> {
        if legacy.is_empty() {
            return Ok(());
        }
        if let SecretStoreStatus::Locked { reason } = &self.status {
            return Err(SecretStoreError::Locked(reason.clone()));
        }

        let mut merged = self.secrets.clone();
        for (server_id, legacy_entry) in legacy {
            let entry = merged.entry(server_id).or_default();
            if entry.server_password.is_none() {
                entry.server_password = legacy_entry.server_password;
            }
            if entry.default_channel_password.is_none() {
                entry.default_channel_password = legacy_entry.default_channel_password;
            }
            if entry.privilege_key.is_none() {
                entry.privilege_key = legacy_entry.privilege_key;
            }
        }
        self.replace_all(merged)
    }

    /// 显式重置本地凭据库：先将旧文件归档为 `.bak`，再重建主密钥并写入校验后的空库以解除 `Locked`。
    pub fn reset(&mut self) -> Result<Option<PathBuf>, SecretStoreError> {
        let path = self.file_path();
        let mut backup = if path.exists() {
            Some(archive_file(&path)?)
        } else {
            None
        };
        #[cfg(any(target_os = "macos", test))]
        {
            let enc_path = self.dir.join(ENCRYPTED_SECRETS_FILE);
            if path != enc_path && enc_path.exists() {
                let enc_backup = archive_file(&enc_path)?;
                if backup.is_none() {
                    backup = Some(enc_backup);
                }
            }
        }

        match &mut self.driver {
            #[cfg(any(target_os = "macos", target_os = "ios", target_os = "windows", test))]
            SecretDriver::Keychain {
                provider,
                cached_key,
            } => {
                let fresh_key = generate_master_key()?;
                if let Err(err) = provider.delete_master_key() {
                    tracing::warn!(
                        target: "session",
                        error = %err,
                        "failed to delete old master key from OS keychain during reset"
                    );
                }
                provider
                    .store_master_key(&fresh_key)
                    .map_err(SecretStoreError::Keychain)
                    .inspect_err(|err| {
                        tracing::warn!(
                            target: "session",
                            error = %err,
                            "failed to store new master key in OS keychain during reset"
                        );
                    })?;
                *cached_key = Some(fresh_key);
            }
            #[cfg(any(target_os = "android", test))]
            SecretDriver::AndroidWrapped {
                provider,
                cached_key,
            } => {
                provider
                    .reset_key()
                    .map_err(SecretStoreError::Keychain)
                    .inspect_err(|err| {
                        tracing::warn!(
                            target: "session",
                            error = %err,
                            "failed to reset Android keystore key during reset"
                        );
                    })?;
                let fresh_key = generate_master_key()?;
                let wrapped = provider
                    .encrypt(&fresh_key[..])
                    .map_err(SecretStoreError::Keychain)
                    .inspect_err(|err| {
                        tracing::warn!(
                            target: "session",
                            error = %err,
                            "failed to wrap new master key with Android keystore during reset"
                        );
                    })?;
                *cached_key = Some((fresh_key, wrapped));
            }
            #[cfg(any(
                target_os = "macos",
                target_os = "linux",
                not(any(target_os = "ios", target_os = "windows", target_os = "android")),
                test
            ))]
            SecretDriver::LocalFile0600 => {}
        }

        let empty = SecretPayload::default().normalized();
        let encoded = encode_payload(&empty, &mut self.driver)?;
        write_atomic_0600(&path, &encoded)?;
        let verified = read_and_decode(&path, &mut self.driver)?;
        if !verified.is_empty() {
            return Err(SecretStoreError::Crypto(
                "reset secret store verification failed".to_string(),
            ));
        }

        self.secrets.clear();
        self.image_host = ImageHostSecrets::default();
        self.status = SecretStoreStatus::Unlocked;
        Ok(backup)
    }
}

fn archive_file(path: &Path) -> Result<PathBuf, SecretStoreError> {
    let backup_path = next_backup_path(path);
    std::fs::rename(path, &backup_path).map_err(|err| {
        tracing::warn!(
            target: "session",
            error = %err,
            backup = %backup_path.display(),
            "failed to archive existing secret store"
        );
        SecretStoreError::Io(format!(
            "failed to archive existing secret store to {}: {err}",
            backup_path.display()
        ))
    })?;
    Ok(backup_path)
}

fn prune_empty(map: BTreeMap<String, ServerSecrets>) -> BTreeMap<String, ServerSecrets> {
    map.into_iter()
        .filter(|(_, secrets)| !secrets.is_empty())
        .collect()
}

fn next_backup_path(path: &Path) -> PathBuf {
    let mut direct_name = path.file_name().unwrap_or_default().to_os_string();
    direct_name.push(".bak");
    let direct = path.with_file_name(direct_name);
    if !direct.exists() {
        return direct;
    }
    let stamp = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map_or(0, |d| d.as_secs());
    let mut stamped_name = path.file_name().unwrap_or_default().to_os_string();
    stamped_name.push(format!(".{stamp}.bak"));
    path.with_file_name(stamped_name)
}

#[cfg(any(
    target_os = "macos",
    target_os = "ios",
    target_os = "windows",
    target_os = "android",
    test
))]
fn generate_master_key() -> Result<Zeroizing<[u8; MASTER_KEY_LEN]>, SecretStoreError> {
    let rng = SystemRandom::new();
    let mut key = Zeroizing::new([0u8; MASTER_KEY_LEN]);
    rng.fill(&mut key[..]).map_err(|_| {
        SecretStoreError::Crypto("failed to generate random master key".to_string())
    })?;
    Ok(key)
}

#[cfg(any(
    target_os = "macos",
    target_os = "ios",
    target_os = "windows",
    target_os = "android",
    test
))]
fn generate_nonce() -> Result<[u8; NONCE_LEN], SecretStoreError> {
    let rng = SystemRandom::new();
    let mut nonce = [0u8; NONCE_LEN];
    rng.fill(&mut nonce)
        .map_err(|_| SecretStoreError::Crypto("failed to generate random nonce".to_string()))?;
    Ok(nonce)
}

#[cfg(any(
    target_os = "macos",
    target_os = "ios",
    target_os = "windows",
    target_os = "android",
    test
))]
fn aes_gcm_encrypt(
    key_bytes: &[u8; MASTER_KEY_LEN],
    nonce_bytes: [u8; NONCE_LEN],
    aad: &[u8],
    plaintext: &[u8],
) -> Result<Vec<u8>, SecretStoreError> {
    let unbound = UnboundKey::new(&AES_256_GCM, key_bytes).map_err(|_| {
        SecretStoreError::Crypto("failed to initialize AES-256-GCM key".to_string())
    })?;
    let key = LessSafeKey::new(unbound);
    let nonce = Nonce::assume_unique_for_key(nonce_bytes);
    let mut in_out = plaintext.to_vec();
    key.seal_in_place_append_tag(nonce, Aad::from(aad), &mut in_out)
        .map_err(|_| SecretStoreError::Crypto("AES-256-GCM encryption failed".to_string()))?;
    Ok(in_out)
}

#[cfg(any(
    target_os = "macos",
    target_os = "ios",
    target_os = "windows",
    target_os = "android",
    test
))]
fn aes_gcm_decrypt(
    key_bytes: &[u8; MASTER_KEY_LEN],
    nonce_bytes: [u8; NONCE_LEN],
    aad: &[u8],
    ciphertext: &[u8],
) -> Result<Zeroizing<Vec<u8>>, SecretStoreError> {
    let unbound = UnboundKey::new(&AES_256_GCM, key_bytes).map_err(|_| {
        SecretStoreError::Crypto("failed to initialize AES-256-GCM key".to_string())
    })?;
    let key = LessSafeKey::new(unbound);
    let nonce = Nonce::assume_unique_for_key(nonce_bytes);
    let mut in_out = ciphertext.to_vec();
    let plain_len = key
        .open_in_place(nonce, Aad::from(aad), &mut in_out)
        .map_err(|_| SecretStoreError::Crypto("AES-256-GCM authentication failed".to_string()))?
        .len();
    in_out.truncate(plain_len);
    Ok(Zeroizing::new(in_out))
}

fn encode_payload(
    payload: &SecretPayload,
    driver: &mut SecretDriver,
) -> Result<Vec<u8>, SecretStoreError> {
    let payload = payload.clone().normalized();
    #[cfg(any(
        target_os = "macos",
        target_os = "ios",
        target_os = "windows",
        target_os = "android",
        test
    ))]
    let json = Zeroizing::new(
        serde_json::to_vec(&payload)
            .map_err(|err| SecretStoreError::InvalidFormat(format!("serialize secrets: {err}")))?,
    );

    match driver {
        #[cfg(any(target_os = "macos", target_os = "ios", target_os = "windows", test))]
        SecretDriver::Keychain {
            provider,
            cached_key,
        } => {
            let key = match cached_key {
                Some(existing) => existing.clone(),
                None => match provider
                    .load_master_key()
                    .map_err(SecretStoreError::Keychain)?
                {
                    Some(loaded) => {
                        *cached_key = Some(loaded.clone());
                        loaded
                    }
                    None => {
                        let fresh = generate_master_key()?;
                        provider
                            .store_master_key(&fresh)
                            .map_err(SecretStoreError::Keychain)
                            .inspect_err(|err| {
                                tracing::warn!(
                                    target: "session",
                                    error = %err,
                                    "failed to store new master key in OS keychain"
                                );
                            })?;
                        tracing::info!(
                            target: "session",
                            "created new master key in OS keychain"
                        );
                        *cached_key = Some(fresh.clone());
                        fresh
                    }
                },
            };
            let nonce = generate_nonce()?;
            let ciphertext = aes_gcm_encrypt(&key, nonce, MAGIC_KEYCHAIN, &json)?;
            let mut out = Vec::with_capacity(MAGIC_KEYCHAIN.len() + NONCE_LEN + ciphertext.len());
            out.extend_from_slice(MAGIC_KEYCHAIN);
            out.extend_from_slice(&nonce);
            out.extend_from_slice(&ciphertext);
            Ok(out)
        }
        #[cfg(any(target_os = "android", test))]
        SecretDriver::AndroidWrapped {
            provider,
            cached_key,
        } => {
            let (key, wrapped) = match cached_key {
                Some(pair) => pair.clone(),
                None => {
                    let fresh = generate_master_key()?;
                    let wrapped = provider
                        .encrypt(&fresh[..])
                        .map_err(SecretStoreError::Keychain)
                        .inspect_err(|err| {
                            tracing::warn!(
                                target: "session",
                                error = %err,
                                "failed to wrap new master key with Android keystore"
                            );
                        })?;
                    tracing::info!(
                        target: "session",
                        "created new master key wrapped by Android keystore"
                    );
                    if wrapped.is_empty() || wrapped.len() > MAX_WRAPPED_KEY_LEN {
                        return Err(SecretStoreError::InvalidFormat(
                            "wrapped Android master key size out of bounds".to_string(),
                        ));
                    }
                    *cached_key = Some((fresh.clone(), wrapped.clone()));
                    (fresh, wrapped)
                }
            };
            let wrapped_len = u16::try_from(wrapped.len()).map_err(|_| {
                SecretStoreError::InvalidFormat("wrapped key exceeds u16 length".to_string())
            })?;
            let mut header = Vec::with_capacity(MAGIC_ANDROID.len() + 2 + wrapped.len());
            header.extend_from_slice(MAGIC_ANDROID);
            header.extend_from_slice(&wrapped_len.to_be_bytes());
            header.extend_from_slice(&wrapped);

            let nonce = generate_nonce()?;
            let ciphertext = aes_gcm_encrypt(&key, nonce, &header, &json)?;
            let mut out = Vec::with_capacity(header.len() + NONCE_LEN + ciphertext.len());
            out.extend_from_slice(&header);
            out.extend_from_slice(&nonce);
            out.extend_from_slice(&ciphertext);
            Ok(out)
        }
        #[cfg(any(
            target_os = "macos",
            target_os = "linux",
            not(any(target_os = "ios", target_os = "windows", target_os = "android")),
            test
        ))]
        SecretDriver::LocalFile0600 => serde_json::to_vec_pretty(&payload)
            .map_err(|err| SecretStoreError::InvalidFormat(format!("serialize secrets: {err}"))),
    }
}

fn read_and_decode(
    path: &Path,
    driver: &mut SecretDriver,
) -> Result<SecretPayload, SecretStoreError> {
    let raw = std::fs::read(path)
        .map_err(|err| SecretStoreError::Io(format!("read {}: {err}", path.display())))?;

    let plaintext: Zeroizing<Vec<u8>> = match driver {
        #[cfg(any(target_os = "macos", target_os = "ios", target_os = "windows", test))]
        SecretDriver::Keychain {
            provider,
            cached_key,
        } => {
            // 非 Linux 平台严禁解析明文格式，仅接受 FLS1 加密信封。
            if raw.len() < MAGIC_KEYCHAIN.len() + NONCE_LEN + 16 || &raw[..4] != MAGIC_KEYCHAIN {
                return Err(SecretStoreError::InvalidFormat(
                    "unrecognized or unencrypted secrets.enc header".to_string(),
                ));
            }
            let key = match cached_key {
                Some(existing) => existing.clone(),
                None => match provider
                    .load_master_key()
                    .map_err(SecretStoreError::Keychain)?
                {
                    Some(loaded) => {
                        *cached_key = Some(loaded.clone());
                        loaded
                    }
                    None => {
                        return Err(SecretStoreError::Keychain(
                            "master key missing from OS keychain".to_string(),
                        ));
                    }
                },
            };
            let mut nonce = [0u8; NONCE_LEN];
            nonce.copy_from_slice(&raw[4..4 + NONCE_LEN]);
            let ciphertext = &raw[4 + NONCE_LEN..];
            aes_gcm_decrypt(&key, nonce, MAGIC_KEYCHAIN, ciphertext)?
        }
        #[cfg(any(target_os = "android", test))]
        SecretDriver::AndroidWrapped {
            provider,
            cached_key,
        } => {
            if raw.len() < MAGIC_ANDROID.len() + 2 + NONCE_LEN + 16 || &raw[..4] != MAGIC_ANDROID {
                return Err(SecretStoreError::InvalidFormat(
                    "unrecognized or unencrypted Android secrets.enc header".to_string(),
                ));
            }
            let wrapped_len = u16::from_be_bytes([raw[4], raw[5]]) as usize;
            let header_len = MAGIC_ANDROID.len() + 2 + wrapped_len;
            if wrapped_len == 0
                || wrapped_len > MAX_WRAPPED_KEY_LEN
                || raw.len() < header_len + NONCE_LEN + 16
            {
                return Err(SecretStoreError::InvalidFormat(
                    "corrupted Android wrapped master key header".to_string(),
                ));
            }
            let header = &raw[..header_len];
            let wrapped = &raw[MAGIC_ANDROID.len() + 2..header_len];
            let key_vec = Zeroizing::new(
                provider
                    .decrypt(wrapped)
                    .map_err(SecretStoreError::Keychain)?,
            );
            let key_arr: [u8; MASTER_KEY_LEN] = key_vec.as_slice().try_into().map_err(|_| {
                SecretStoreError::Crypto(
                    "unwrapped Android master key has wrong length".to_string(),
                )
            })?;
            let key = Zeroizing::new(key_arr);
            let mut nonce = [0u8; NONCE_LEN];
            nonce.copy_from_slice(&raw[header_len..header_len + NONCE_LEN]);
            let ciphertext = &raw[header_len + NONCE_LEN..];
            let plain = aes_gcm_decrypt(&key, nonce, header, ciphertext)?;
            *cached_key = Some((key, wrapped.to_vec()));
            plain
        }
        #[cfg(any(
            target_os = "macos",
            target_os = "linux",
            not(any(target_os = "ios", target_os = "windows", target_os = "android")),
            test
        ))]
        SecretDriver::LocalFile0600 => Zeroizing::new(raw),
    };

    let payload: SecretPayload = serde_json::from_slice(&plaintext).map_err(|err| {
        SecretStoreError::InvalidFormat(format!("invalid secret store JSON payload: {err}"))
    })?;
    Ok(payload.normalized())
}

pub(crate) fn write_atomic_0600(path: &Path, bytes: &[u8]) -> Result<(), SecretStoreError> {
    crate::atomic_fs::write_atomic(path, bytes, crate::atomic_fs::AtomicWriteOptions::SENSITIVE)
        .map_err(|err| {
            tracing::warn!(
                target: "session",
                error = %err,
                path = %path.display(),
                "atomic 0600 write failed"
            );
            SecretStoreError::Io(format!("atomic write to {} failed: {err}", path.display()))
        })
}

// ── 平台原语实现 ────────────────────────────────────────────────────────────

#[cfg(any(target_os = "macos", test))]
const ERR_SEC_MISSING_ENTITLEMENT_VALUE: i32 = -34018;

/// 检测当前 macOS 进程是否具备 Data Protection Keychain 所需的非 ad-hoc 签名、Team ID 与 entitlement。
/// `SecItemCopyMatching` 在缺少 entitlement 时常返回 `-25300` 而非 `-34018`，写入才会报错，因此必须先校验签名元数据。
#[cfg(target_os = "macos")]
fn has_data_protection_keychain_entitlement() -> bool {
    use std::ffi::c_void;
    use std::ptr;

    const K_SEC_CS_SIGNING_INFORMATION: u32 = 2;
    const K_SEC_CS_DYNAMIC_INFORMATION: u32 = 8;
    const K_SEC_CODE_SIGNATURE_ADHOC: i64 = 2;
    const K_CF_STRING_ENCODING_UTF8: u32 = 0x0800_0100;
    const K_CF_NUMBER_SINT64_TYPE: isize = 4;

    #[link(name = "Security", kind = "framework")]
    unsafe extern "C" {
        static kSecCodeInfoFlags: *const c_void;
        static kSecCodeInfoTeamIdentifier: *const c_void;
        static kSecCodeInfoEntitlementsDict: *const c_void;

        fn SecCodeCopySelf(flags: u32, self_code: *mut *mut c_void) -> i32;
        fn SecCodeCopyStaticCode(
            code: *const c_void,
            flags: u32,
            static_code: *mut *mut c_void,
        ) -> i32;
        fn SecCodeCopySigningInformation(
            code: *const c_void,
            flags: u32,
            information: *mut *const c_void,
        ) -> i32;
    }

    #[link(name = "CoreFoundation", kind = "framework")]
    unsafe extern "C" {
        fn CFRelease(cf: *const c_void);
        fn CFGetTypeID(cf: *const c_void) -> usize;
        fn CFNumberGetTypeID() -> usize;
        fn CFNumberGetValue(number: *const c_void, the_type: isize, value_ptr: *mut c_void) -> u8;
        fn CFStringGetTypeID() -> usize;
        fn CFStringGetLength(the_string: *const c_void) -> isize;
        fn CFStringCreateWithBytes(
            alloc: *const c_void,
            bytes: *const u8,
            num_bytes: isize,
            encoding: u32,
            is_external_representation: u8,
        ) -> *const c_void;
        fn CFDictionaryGetTypeID() -> usize;
        fn CFDictionaryGetValue(the_dict: *const c_void, key: *const c_void) -> *const c_void;
        fn CFDictionaryContainsKey(the_dict: *const c_void, key: *const c_void) -> u8;
    }

    struct CfGuard(*const c_void);
    impl Drop for CfGuard {
        fn drop(&mut self) {
            if !self.0.is_null() {
                // SAFETY: `CfGuard` owns one retain count from a CoreFoundation/Security Copy/Create call.
                unsafe { CFRelease(self.0) };
            }
        }
    }

    // SAFETY: All calls follow CoreFoundation Create/Copy ownership rules with `CfGuard` releasing non-null refs.
    unsafe {
        let mut self_code: *mut c_void = ptr::null_mut();
        if SecCodeCopySelf(0, &mut self_code) != 0 || self_code.is_null() {
            return false;
        }
        let _self_guard = CfGuard(self_code.cast());

        let mut static_code: *mut c_void = ptr::null_mut();
        if SecCodeCopyStaticCode(self_code, 0, &mut static_code) != 0 || static_code.is_null() {
            return false;
        }
        let _static_guard = CfGuard(static_code.cast());

        let mut info: *const c_void = ptr::null();
        let flags = K_SEC_CS_SIGNING_INFORMATION | K_SEC_CS_DYNAMIC_INFORMATION;
        if SecCodeCopySigningInformation(static_code, flags, &mut info) != 0 || info.is_null() {
            return false;
        }
        let _info_guard = CfGuard(info);
        if CFGetTypeID(info) != CFDictionaryGetTypeID() {
            return false;
        }

        // 1. 必须是正式签名（非 ad-hoc）。
        let cs_flags_ref = CFDictionaryGetValue(info, kSecCodeInfoFlags);
        if cs_flags_ref.is_null() || CFGetTypeID(cs_flags_ref) != CFNumberGetTypeID() {
            return false;
        }
        let mut cs_flags: i64 = 0;
        if CFNumberGetValue(
            cs_flags_ref,
            K_CF_NUMBER_SINT64_TYPE,
            (&mut cs_flags as *mut i64).cast(),
        ) == 0
            || (cs_flags & K_SEC_CODE_SIGNATURE_ADHOC) != 0
        {
            return false;
        }

        // 2. 必须具备非空 Team ID。
        let team_ref = CFDictionaryGetValue(info, kSecCodeInfoTeamIdentifier);
        if team_ref.is_null()
            || CFGetTypeID(team_ref) != CFStringGetTypeID()
            || CFStringGetLength(team_ref) <= 0
        {
            return false;
        }

        // 3. 必须携带 Data Protection Keychain 所需 entitlement 之一。
        let ents_ref = CFDictionaryGetValue(info, kSecCodeInfoEntitlementsDict);
        if ents_ref.is_null() || CFGetTypeID(ents_ref) != CFDictionaryGetTypeID() {
            return false;
        }
        const REQUIRED_KEYS: [&str; 3] = [
            "keychain-access-groups",
            "com.apple.application-identifier",
            "com.apple.security.application-groups",
        ];
        for key in REQUIRED_KEYS {
            let cf_key = CfGuard(CFStringCreateWithBytes(
                ptr::null(),
                key.as_ptr(),
                key.len() as isize,
                K_CF_STRING_ENCODING_UTF8,
                0,
            ));
            if !cf_key.0.is_null() && CFDictionaryContainsKey(ents_ref, cf_key.0) != 0 {
                return true;
            }
        }
        false
    }
}

#[cfg(all(any(target_os = "macos", target_os = "ios"), not(test)))]
struct AppleKeychainProvider;

#[cfg(all(any(target_os = "macos", target_os = "ios"), not(test)))]
impl AppleKeychainProvider {
    fn protected_options() -> security_framework::passwords::PasswordOptions {
        let mut options = security_framework::passwords::PasswordOptions::new_generic_password(
            APPLE_KEYCHAIN_SERVICE,
            APPLE_KEYCHAIN_ACCOUNT,
        );
        options.use_protected_keychain();
        options
    }

    #[cfg(target_os = "macos")]
    fn load_master_key_with_status() -> KeychainProbeResult {
        match security_framework::passwords::generic_password(Self::protected_options()) {
            Ok(bytes) => {
                let bytes = Zeroizing::new(bytes);
                let arr: [u8; MASTER_KEY_LEN] = bytes.as_slice().try_into().map_err(|_| {
                    (
                        None,
                        "stored keychain master key has unexpected length".to_string(),
                    )
                })?;
                Ok(Some(Zeroizing::new(arr)))
            }
            Err(err) if err.code() == ERR_SEC_ITEM_NOT_FOUND => Ok(None),
            Err(err) => Err((
                Some(err.code()),
                format!(
                    "Apple Keychain read failed (OSStatus={}): {err}",
                    err.code()
                ),
            )),
        }
    }
}

#[cfg(all(any(target_os = "macos", target_os = "ios"), not(test)))]
impl KeychainProvider for AppleKeychainProvider {
    fn load_master_key(&self) -> Result<Option<Zeroizing<[u8; MASTER_KEY_LEN]>>, String> {
        match security_framework::passwords::generic_password(Self::protected_options()) {
            Ok(bytes) => {
                let bytes = Zeroizing::new(bytes);
                let arr: [u8; MASTER_KEY_LEN] = bytes
                    .as_slice()
                    .try_into()
                    .map_err(|_| "stored keychain master key has unexpected length".to_string())?;
                Ok(Some(Zeroizing::new(arr)))
            }
            Err(err) if err.code() == ERR_SEC_ITEM_NOT_FOUND => Ok(None),
            Err(err) => Err(format!(
                "Apple Keychain read failed (OSStatus={}): {err}",
                err.code()
            )),
        }
    }

    fn store_master_key(&self, key: &[u8; MASTER_KEY_LEN]) -> Result<(), String> {
        security_framework::passwords::set_generic_password_options(key, Self::protected_options())
            .map_err(|err| {
                format!(
                    "Apple Keychain write failed (OSStatus={}): {err}",
                    err.code()
                )
            })
    }

    fn delete_master_key(&self) -> Result<(), String> {
        match security_framework::passwords::delete_generic_password_options(
            Self::protected_options(),
        ) {
            Ok(()) => Ok(()),
            Err(err) if err.code() == ERR_SEC_ITEM_NOT_FOUND => Ok(()),
            Err(err) => Err(format!(
                "Apple Keychain delete failed (OSStatus={}): {err}",
                err.code()
            )),
        }
    }
}

#[cfg(all(target_os = "macos", not(test)))]
struct AppleLegacyKeychainProvider;

#[cfg(all(target_os = "macos", not(test)))]
impl KeychainProvider for AppleLegacyKeychainProvider {
    fn load_master_key(&self) -> Result<Option<Zeroizing<[u8; MASTER_KEY_LEN]>>, String> {
        match security_framework::passwords::get_generic_password(
            APPLE_KEYCHAIN_SERVICE,
            APPLE_KEYCHAIN_ACCOUNT,
        ) {
            Ok(bytes) => {
                let bytes = Zeroizing::new(bytes);
                let arr: [u8; MASTER_KEY_LEN] = bytes.as_slice().try_into().map_err(|_| {
                    "stored legacy keychain master key has unexpected length".to_string()
                })?;
                Ok(Some(Zeroizing::new(arr)))
            }
            Err(err) if err.code() == ERR_SEC_ITEM_NOT_FOUND => Ok(None),
            Err(err) => Err(format!(
                "Apple legacy Keychain read failed (OSStatus={}): {err}",
                err.code()
            )),
        }
    }

    fn store_master_key(&self, _key: &[u8; MASTER_KEY_LEN]) -> Result<(), String> {
        Err("Apple legacy Keychain writes are disabled".to_string())
    }

    fn delete_master_key(&self) -> Result<(), String> {
        match security_framework::passwords::delete_generic_password(
            APPLE_KEYCHAIN_SERVICE,
            APPLE_KEYCHAIN_ACCOUNT,
        ) {
            Ok(()) => Ok(()),
            Err(err) if err.code() == ERR_SEC_ITEM_NOT_FOUND => Ok(()),
            Err(err) => Err(format!(
                "Apple legacy Keychain delete failed (OSStatus={}): {err}",
                err.code()
            )),
        }
    }
}

#[cfg(all(target_os = "windows", not(test)))]
struct WindowsCredentialProvider;

#[cfg(all(target_os = "windows", not(test)))]
impl WindowsCredentialProvider {
    fn wide_nul(input: &str) -> Vec<u16> {
        input.encode_utf16().chain(std::iter::once(0)).collect()
    }
}

#[cfg(all(target_os = "windows", not(test)))]
impl KeychainProvider for WindowsCredentialProvider {
    fn load_master_key(&self) -> Result<Option<Zeroizing<[u8; MASTER_KEY_LEN]>>, String> {
        use windows_sys::Win32::Foundation::{ERROR_NOT_FOUND, GetLastError};
        use windows_sys::Win32::Security::Credentials::{
            CRED_TYPE_GENERIC, CREDENTIALW, CredFree, CredReadW,
        };

        let target = Self::wide_nul(WINDOWS_CRED_TARGET);
        let mut cred_ptr: *mut CREDENTIALW = std::ptr::null_mut();
        // SAFETY: `target` is NUL-terminated UTF-16 and `cred_ptr` receives the Windows-allocated credential block.
        let ok = unsafe { CredReadW(target.as_ptr(), CRED_TYPE_GENERIC, 0, &mut cred_ptr) };
        if ok == 0 {
            // SAFETY: Win32 thread-local error code retrieval.
            let code = unsafe { GetLastError() };
            if code == ERROR_NOT_FOUND {
                return Ok(None);
            }
            return Err(format!(
                "Windows Credential Manager read failed (code={code})"
            ));
        }
        if cred_ptr.is_null() {
            return Err("Windows Credential Manager returned null credential".to_string());
        }
        // SAFETY: `CredReadW` succeeded and `cred_ptr` is freed unconditionally with `CredFree`.
        let result = unsafe {
            let cred = &*cred_ptr;
            let len = cred.CredentialBlobSize as usize;
            let out = if cred.CredentialBlob.is_null() || len != MASTER_KEY_LEN {
                Err("stored Windows credential master key has unexpected length".to_string())
            } else {
                let slice = std::slice::from_raw_parts(cred.CredentialBlob, len);
                let mut arr = Zeroizing::new([0u8; MASTER_KEY_LEN]);
                arr.copy_from_slice(slice);
                Ok(Some(arr))
            };
            CredFree(cred_ptr.cast());
            out
        };
        result
    }

    fn store_master_key(&self, key: &[u8; MASTER_KEY_LEN]) -> Result<(), String> {
        use windows_sys::Win32::Foundation::GetLastError;
        use windows_sys::Win32::Security::Credentials::{
            CRED_PERSIST_LOCAL_MACHINE, CRED_TYPE_GENERIC, CREDENTIALW, CredWriteW,
        };

        let mut target = Self::wide_nul(WINDOWS_CRED_TARGET);
        let mut user = Self::wide_nul(WINDOWS_CRED_USER);
        let mut blob = Zeroizing::new(key.to_vec());
        let cred = CREDENTIALW {
            Type: CRED_TYPE_GENERIC,
            TargetName: target.as_mut_ptr(),
            CredentialBlobSize: blob.len() as u32,
            CredentialBlob: blob.as_mut_ptr(),
            Persist: CRED_PERSIST_LOCAL_MACHINE,
            UserName: user.as_mut_ptr(),
            ..Default::default()
        };
        // SAFETY: all pointers inside `cred` remain valid for the duration of `CredWriteW`.
        let ok = unsafe { CredWriteW(&cred, 0) };
        if ok == 0 {
            // SAFETY: Win32 thread-local error code retrieval.
            let code = unsafe { GetLastError() };
            return Err(format!(
                "Windows Credential Manager write failed (code={code})"
            ));
        }
        Ok(())
    }

    fn delete_master_key(&self) -> Result<(), String> {
        use windows_sys::Win32::Foundation::{ERROR_NOT_FOUND, GetLastError};
        use windows_sys::Win32::Security::Credentials::{CRED_TYPE_GENERIC, CredDeleteW};

        let target = Self::wide_nul(WINDOWS_CRED_TARGET);
        // SAFETY: `target` is NUL-terminated UTF-16.
        let ok = unsafe { CredDeleteW(target.as_ptr(), CRED_TYPE_GENERIC, 0) };
        if ok == 0 {
            // SAFETY: Win32 thread-local error code retrieval.
            let code = unsafe { GetLastError() };
            if code != ERROR_NOT_FOUND {
                return Err(format!(
                    "Windows Credential Manager delete failed (code={code})"
                ));
            }
        }
        Ok(())
    }
}

#[cfg(all(target_os = "android", not(test)))]
struct UnregisteredAndroidKeyWrap;

#[cfg(all(target_os = "android", not(test)))]
impl KeyWrapProvider for UnregisteredAndroidKeyWrap {
    fn encrypt(&self, _plaintext: &[u8]) -> Result<Vec<u8>, String> {
        Err("Android Keystore bridge is not initialized".to_string())
    }

    fn decrypt(&self, _ciphertext: &[u8]) -> Result<Vec<u8>, String> {
        Err("Android Keystore bridge is not initialized".to_string())
    }
}

#[cfg(test)]
#[derive(Default)]
pub(crate) struct InMemoryKeychain {
    key: std::sync::Mutex<Option<Zeroizing<[u8; MASTER_KEY_LEN]>>>,
    fail_with: std::sync::Mutex<Option<String>>,
}

#[cfg(test)]
impl InMemoryKeychain {
    pub(crate) fn with_error(message: &str) -> Self {
        Self {
            key: std::sync::Mutex::new(None),
            fail_with: std::sync::Mutex::new(Some(message.to_string())),
        }
    }
}

#[cfg(test)]
impl KeychainProvider for InMemoryKeychain {
    fn load_master_key(&self) -> Result<Option<Zeroizing<[u8; MASTER_KEY_LEN]>>, String> {
        if let Some(err) = self.fail_with.lock().unwrap().clone() {
            return Err(err);
        }
        Ok(self.key.lock().unwrap().clone())
    }

    fn store_master_key(&self, key: &[u8; MASTER_KEY_LEN]) -> Result<(), String> {
        if let Some(err) = self.fail_with.lock().unwrap().clone() {
            return Err(err);
        }
        *self.key.lock().unwrap() = Some(Zeroizing::new(*key));
        Ok(())
    }

    fn delete_master_key(&self) -> Result<(), String> {
        if let Some(err) = self.fail_with.lock().unwrap().clone() {
            return Err(err);
        }
        *self.key.lock().unwrap() = None;
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::Mutex;

    struct MockAndroidWrap {
        kek: Mutex<[u8; MASTER_KEY_LEN]>,
        fail_decrypt: Mutex<bool>,
    }

    impl MockAndroidWrap {
        fn new(seed: u8) -> Self {
            Self {
                kek: Mutex::new([seed; MASTER_KEY_LEN]),
                fail_decrypt: Mutex::new(false),
            }
        }
    }

    impl KeyWrapProvider for MockAndroidWrap {
        fn encrypt(&self, plaintext: &[u8]) -> Result<Vec<u8>, String> {
            let kek = *self.kek.lock().unwrap();
            let nonce = generate_nonce().map_err(|e| e.to_string())?;
            let ct = aes_gcm_encrypt(&kek, nonce, b"android-ks", plaintext)
                .map_err(|e| e.to_string())?;
            let mut out = Vec::with_capacity(NONCE_LEN + ct.len());
            out.extend_from_slice(&nonce);
            out.extend_from_slice(&ct);
            Ok(out)
        }

        fn decrypt(&self, ciphertext: &[u8]) -> Result<Vec<u8>, String> {
            if *self.fail_decrypt.lock().unwrap() {
                return Err("Android Keystore key invalidated".to_string());
            }
            if ciphertext.len() < NONCE_LEN + 16 {
                return Err("wrapped blob too short".to_string());
            }
            let kek = *self.kek.lock().unwrap();
            let mut nonce = [0u8; NONCE_LEN];
            nonce.copy_from_slice(&ciphertext[..NONCE_LEN]);
            let plain = aes_gcm_decrypt(&kek, nonce, b"android-ks", &ciphertext[NONCE_LEN..])
                .map_err(|e| e.to_string())?;
            Ok(plain.to_vec())
        }

        fn reset_key(&self) -> Result<(), String> {
            let mut guard = self.kek.lock().unwrap();
            guard[0] = guard[0].wrapping_add(1);
            *self.fail_decrypt.lock().unwrap() = false;
            Ok(())
        }
    }

    fn temp_dir(tag: &str) -> PathBuf {
        let dir =
            std::env::temp_dir().join(format!("flspeak-secrets-{tag}-{:x}", rand::random::<u64>()));
        std::fs::create_dir_all(&dir).unwrap();
        dir
    }

    fn sample_map() -> BTreeMap<String, ServerSecrets> {
        let mut map = BTreeMap::new();
        map.insert(
            "ts.example.com:9987".to_string(),
            ServerSecrets {
                server_password: Some("  s3cr3t  ".into()),
                default_channel_password: Some("ch-pw".into()),
                privilege_key: Some("TOKEN-1".into()),
            },
        );
        map
    }

    #[test]
    fn keychain_store_encrypts_reloads_locks_on_corruption_and_resets_with_bak() {
        let dir = temp_dir("keychain");
        let keychain = Arc::new(InMemoryKeychain::default());

        let mut store = SecretStore::open(
            dir.clone(),
            SecretDriver::Keychain {
                provider: Arc::clone(&keychain) as Arc<dyn KeychainProvider>,
                cached_key: None,
            },
        );
        assert!(!store.is_locked());
        store.replace_all(sample_map()).unwrap();

        let raw = std::fs::read(dir.join(ENCRYPTED_SECRETS_FILE)).unwrap();
        assert_eq!(&raw[..4], MAGIC_KEYCHAIN);
        let raw_text = String::from_utf8_lossy(&raw);
        assert!(!raw_text.contains("s3cr3t"));
        assert!(!raw_text.contains("TOKEN-1"));

        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            let mode = std::fs::metadata(dir.join(ENCRYPTED_SECRETS_FILE))
                .unwrap()
                .permissions()
                .mode()
                & 0o777;
            assert_eq!(mode, 0o600);
        }

        // 重启使用同一钥匙串可完整解密。
        let reopened = SecretStore::open(
            dir.clone(),
            SecretDriver::Keychain {
                provider: Arc::clone(&keychain) as Arc<dyn KeychainProvider>,
                cached_key: None,
            },
        );
        assert!(!reopened.is_locked());
        assert_eq!(reopened.all(), &sample_map());

        // 模拟钥匙串换了一把新密钥导致无法解密：必须进入 Locked、阻断写入且保留原文件。
        let wrong_keychain = Arc::new(InMemoryKeychain::default());
        let mut locked = SecretStore::open(
            dir.clone(),
            SecretDriver::Keychain {
                provider: Arc::clone(&wrong_keychain) as Arc<dyn KeychainProvider>,
                cached_key: None,
            },
        );
        assert!(locked.is_locked());
        assert!(matches!(
            locked.replace_all(sample_map()),
            Err(SecretStoreError::Locked(_))
        ));
        assert_eq!(
            std::fs::read(dir.join(ENCRYPTED_SECRETS_FILE)).unwrap(),
            raw
        );

        // 显式 reset 必须先归档为 .bak，再生成新主密钥与空库解锁。
        let backup = locked.reset().unwrap().unwrap();
        assert_eq!(backup, dir.join("secrets.enc.bak"));
        assert_eq!(std::fs::read(&backup).unwrap(), raw);
        assert!(!locked.is_locked());
        assert!(locked.all().is_empty());

        locked.replace_all(sample_map()).unwrap();
        let after_reset = SecretStore::open(
            dir.clone(),
            SecretDriver::Keychain {
                provider: wrong_keychain as Arc<dyn KeychainProvider>,
                cached_key: None,
            },
        );
        assert!(!after_reset.is_locked());
        assert_eq!(after_reset.all(), &sample_map());

        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn non_linux_encrypted_store_strictly_rejects_plaintext_payload() {
        let dir = temp_dir("reject-plain");
        let keychain = Arc::new(InMemoryKeychain::default());
        let plaintext =
            br#"{"version":1,"servers":{"ts.example.com:9987":{"serverPassword":"leak"}}}"#;
        std::fs::write(dir.join(ENCRYPTED_SECRETS_FILE), plaintext).unwrap();

        let store = SecretStore::open(
            dir.clone(),
            SecretDriver::Keychain {
                provider: keychain,
                cached_key: None,
            },
        );
        assert!(store.is_locked());
        assert!(store.all().is_empty());
        // 原文件不被破坏。
        assert_eq!(
            std::fs::read(dir.join(ENCRYPTED_SECRETS_FILE)).unwrap(),
            plaintext
        );

        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn android_wrapped_store_embeds_wrapped_key_in_header_and_recovers_via_reset() {
        let dir = temp_dir("android");
        let wrap = Arc::new(MockAndroidWrap::new(0x42));

        let mut store = SecretStore::open(
            dir.clone(),
            SecretDriver::AndroidWrapped {
                provider: Arc::clone(&wrap) as Arc<dyn KeyWrapProvider>,
                cached_key: None,
            },
        );
        assert!(!store.is_locked());
        store.replace_all(sample_map()).unwrap();

        let raw = std::fs::read(dir.join(ENCRYPTED_SECRETS_FILE)).unwrap();
        assert_eq!(&raw[..4], MAGIC_ANDROID);
        assert!(!String::from_utf8_lossy(&raw).contains("s3cr3t"));

        // 重启解包文件头主密钥并解密。
        let reopened = SecretStore::open(
            dir.clone(),
            SecretDriver::AndroidWrapped {
                provider: Arc::clone(&wrap) as Arc<dyn KeyWrapProvider>,
                cached_key: None,
            },
        );
        assert!(!reopened.is_locked());
        assert_eq!(reopened.all(), &sample_map());

        // 模拟系统重装/恢复备份导致 Android Keystore 密钥失效 -> 进入 Locked -> reset 归档并重建。
        *wrap.fail_decrypt.lock().unwrap() = true;
        let mut locked = SecretStore::open(
            dir.clone(),
            SecretDriver::AndroidWrapped {
                provider: Arc::clone(&wrap) as Arc<dyn KeyWrapProvider>,
                cached_key: None,
            },
        );
        assert!(locked.is_locked());
        assert!(matches!(
            locked.replace_all(sample_map()),
            Err(SecretStoreError::Locked(_))
        ));

        let backup = locked.reset().unwrap().unwrap();
        assert!(backup.exists());
        assert!(!locked.is_locked());
        locked.replace_all(sample_map()).unwrap();
        assert_eq!(locked.all(), &sample_map());

        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn linux_plain_store_uses_distinct_secrets_json_with_0600() {
        let dir = temp_dir("linux");
        let mut store = SecretStore::open(dir.clone(), SecretDriver::LocalFile0600);
        assert_eq!(store.file_path(), dir.join(LINUX_PLAIN_SECRETS_FILE));
        store.replace_all(sample_map()).unwrap();
        assert!(dir.join(LINUX_PLAIN_SECRETS_FILE).exists());
        assert!(!dir.join(ENCRYPTED_SECRETS_FILE).exists());

        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            let mode = std::fs::metadata(dir.join(LINUX_PLAIN_SECRETS_FILE))
                .unwrap()
                .permissions()
                .mode()
                & 0o777;
            assert_eq!(mode, 0o600);
        }

        let reopened = SecretStore::open(dir.clone(), SecretDriver::LocalFile0600);
        assert_eq!(reopened.all(), &sample_map());

        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn image_host_secrets_redact_debug_and_coexist_with_server_secrets() {
        let dir = temp_dir("image-host");
        let keychain = Arc::new(InMemoryKeychain::default());
        let mut store = SecretStore::open(
            dir.clone(),
            SecretDriver::Keychain {
                provider: Arc::clone(&keychain) as Arc<dyn KeychainProvider>,
                cached_key: None,
            },
        );

        let image_secrets = ImageHostSecrets {
            cloud_cdk: Some("  FLS-SECRET-CDK  ".into()),
            http_put_token: Some("  bearer-secret  ".into()),
        };
        let debug_text = format!("{image_secrets:?}");
        assert!(!debug_text.contains("FLS-SECRET-CDK"));
        assert!(!debug_text.contains("bearer-secret"));
        assert!(debug_text.contains("[redacted]"));

        store.replace_all(sample_map()).unwrap();
        store.set_image_host(image_secrets).unwrap();
        assert_eq!(store.all(), &sample_map());
        assert_eq!(
            store.image_host().cloud_cdk.as_deref(),
            Some("FLS-SECRET-CDK")
        );
        assert_eq!(
            store.image_host().http_put_token.as_deref(),
            Some("bearer-secret")
        );

        // Updating server secrets must preserve image host secrets.
        let mut updated_servers = sample_map();
        updated_servers.insert(
            "other.example.com:9987".into(),
            ServerSecrets {
                server_password: Some("other-pw".into()),
                ..ServerSecrets::default()
            },
        );
        store.replace_all(updated_servers.clone()).unwrap();
        assert_eq!(
            store.image_host().cloud_cdk.as_deref(),
            Some("FLS-SECRET-CDK")
        );
        assert_eq!(
            store.image_host().http_put_token.as_deref(),
            Some("bearer-secret")
        );

        let reopened = SecretStore::open(
            dir.clone(),
            SecretDriver::Keychain {
                provider: Arc::clone(&keychain) as Arc<dyn KeychainProvider>,
                cached_key: None,
            },
        );
        assert_eq!(reopened.all(), &updated_servers);
        assert_eq!(
            reopened.image_host().cloud_cdk.as_deref(),
            Some("FLS-SECRET-CDK")
        );
        assert_eq!(
            reopened.image_host().http_put_token.as_deref(),
            Some("bearer-secret")
        );

        // Reset clears both server and image host secrets.
        store.reset().unwrap();
        assert!(store.all().is_empty());
        assert!(store.image_host().is_empty());

        let _ = std::fs::remove_dir_all(&dir);
    }

    struct TrackingKeychain {
        inner: InMemoryKeychain,
        calls: std::sync::atomic::AtomicUsize,
        deleted: std::sync::atomic::AtomicBool,
    }

    impl TrackingKeychain {
        fn new() -> Self {
            Self {
                inner: InMemoryKeychain::default(),
                calls: std::sync::atomic::AtomicUsize::new(0),
                deleted: std::sync::atomic::AtomicBool::new(false),
            }
        }
    }

    impl KeychainProvider for TrackingKeychain {
        fn load_master_key(&self) -> Result<Option<Zeroizing<[u8; MASTER_KEY_LEN]>>, String> {
            self.calls.fetch_add(1, std::sync::atomic::Ordering::SeqCst);
            self.inner.load_master_key()
        }

        fn store_master_key(&self, key: &[u8; MASTER_KEY_LEN]) -> Result<(), String> {
            self.inner.store_master_key(key)
        }

        fn delete_master_key(&self) -> Result<(), String> {
            self.deleted
                .store(true, std::sync::atomic::Ordering::SeqCst);
            self.inner.delete_master_key()
        }
    }

    #[test]
    fn macos_adhoc_fallback_skips_legacy_keychain_when_no_encrypted_file() {
        let dir = temp_dir("macos-adhoc-fresh");
        let dp = Arc::new(InMemoryKeychain::default());
        let legacy = Arc::new(TrackingKeychain::new());

        let mut store = SecretStore::open_macos_with_probe(
            dir.clone(),
            dp,
            Err((
                Some(ERR_SEC_MISSING_ENTITLEMENT_VALUE),
                "missing entitlement".into(),
            )),
            Arc::clone(&legacy) as Arc<dyn KeychainProvider>,
        );
        assert!(!store.is_locked());
        assert_eq!(store.file_path(), dir.join(LINUX_PLAIN_SECRETS_FILE));
        assert_eq!(legacy.calls.load(std::sync::atomic::Ordering::SeqCst), 0);

        store
            .set_image_host(ImageHostSecrets {
                cloud_cdk: Some("FLS-ADHOC".into()),
                http_put_token: None,
            })
            .unwrap();
        assert!(dir.join(LINUX_PLAIN_SECRETS_FILE).exists());
        assert!(!dir.join(ENCRYPTED_SECRETS_FILE).exists());

        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn macos_adhoc_fallback_migrates_legacy_encrypted_store_once() {
        let dir = temp_dir("macos-adhoc-migrate");
        let legacy = Arc::new(TrackingKeychain::new());
        let mut old_store = SecretStore::open(
            dir.clone(),
            SecretDriver::Keychain {
                provider: Arc::clone(&legacy) as Arc<dyn KeychainProvider>,
                cached_key: None,
            },
        );
        old_store.replace_all(sample_map()).unwrap();
        old_store
            .set_image_host(ImageHostSecrets {
                cloud_cdk: Some("FLS-MIGRATE".into()),
                http_put_token: Some("tok-mig".into()),
            })
            .unwrap();
        assert!(dir.join(ENCRYPTED_SECRETS_FILE).exists());

        let dp = Arc::new(InMemoryKeychain::default());
        let migrated = SecretStore::open_macos_with_probe(
            dir.clone(),
            dp,
            Err((
                Some(ERR_SEC_MISSING_ENTITLEMENT_VALUE),
                "missing entitlement".into(),
            )),
            Arc::clone(&legacy) as Arc<dyn KeychainProvider>,
        );
        assert!(!migrated.is_locked());
        assert_eq!(migrated.file_path(), dir.join(LINUX_PLAIN_SECRETS_FILE));
        assert_eq!(migrated.all(), &sample_map());
        assert_eq!(
            migrated.image_host().cloud_cdk.as_deref(),
            Some("FLS-MIGRATE")
        );
        assert_eq!(
            migrated.image_host().http_put_token.as_deref(),
            Some("tok-mig")
        );
        assert!(dir.join(LINUX_PLAIN_SECRETS_FILE).exists());
        assert!(!dir.join(ENCRYPTED_SECRETS_FILE).exists());
        assert!(legacy.deleted.load(std::sync::atomic::Ordering::SeqCst));

        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn macos_adhoc_fallback_locks_on_legacy_failure_and_reset_archives_enc() {
        let dir = temp_dir("macos-adhoc-locked");
        let original_legacy = Arc::new(InMemoryKeychain::default());
        let mut old_store = SecretStore::open(
            dir.clone(),
            SecretDriver::Keychain {
                provider: original_legacy,
                cached_key: None,
            },
        );
        old_store.replace_all(sample_map()).unwrap();
        let raw_enc = std::fs::read(dir.join(ENCRYPTED_SECRETS_FILE)).unwrap();

        let failing_legacy = Arc::new(InMemoryKeychain::with_error("user denied"));
        let dp = Arc::new(InMemoryKeychain::default());
        let mut locked = SecretStore::open_macos_with_probe(
            dir.clone(),
            dp,
            Err((
                Some(ERR_SEC_MISSING_ENTITLEMENT_VALUE),
                "missing entitlement".into(),
            )),
            failing_legacy,
        );
        assert!(locked.is_locked());
        assert_eq!(
            std::fs::read(dir.join(ENCRYPTED_SECRETS_FILE)).unwrap(),
            raw_enc
        );

        let backup = locked.reset().unwrap().unwrap();
        assert_eq!(backup, dir.join("secrets.enc.bak"));
        assert_eq!(std::fs::read(&backup).unwrap(), raw_enc);
        assert!(!locked.is_locked());
        assert!(dir.join(LINUX_PLAIN_SECRETS_FILE).exists());
        assert!(!dir.join(ENCRYPTED_SECRETS_FILE).exists());

        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn macos_entitled_data_protection_upgrades_sandbox_secrets_json_to_enc() {
        let dir = temp_dir("macos-dp-upgrade");
        let mut plain_store = SecretStore::open(dir.clone(), SecretDriver::LocalFile0600);
        plain_store.replace_all(sample_map()).unwrap();
        plain_store
            .set_image_host(ImageHostSecrets {
                cloud_cdk: Some("FLS-UPGRADE".into()),
                http_put_token: None,
            })
            .unwrap();
        assert!(dir.join(LINUX_PLAIN_SECRETS_FILE).exists());

        let dp = Arc::new(InMemoryKeychain::default());
        let legacy = Arc::new(TrackingKeychain::new());
        let upgraded = SecretStore::open_macos_with_probe(
            dir.clone(),
            Arc::clone(&dp) as Arc<dyn KeychainProvider>,
            Ok(None),
            Arc::clone(&legacy) as Arc<dyn KeychainProvider>,
        );
        assert!(!upgraded.is_locked());
        assert_eq!(upgraded.file_path(), dir.join(ENCRYPTED_SECRETS_FILE));
        assert_eq!(upgraded.all(), &sample_map());
        assert_eq!(
            upgraded.image_host().cloud_cdk.as_deref(),
            Some("FLS-UPGRADE")
        );
        assert!(dir.join(ENCRYPTED_SECRETS_FILE).exists());
        assert!(!dir.join(LINUX_PLAIN_SECRETS_FILE).exists());
        assert_eq!(legacy.calls.load(std::sync::atomic::Ordering::SeqCst), 0);

        let _ = std::fs::remove_dir_all(&dir);
    }

    #[cfg(target_os = "macos")]
    #[test]
    fn macos_adhoc_test_binary_lacks_data_protection_keychain_entitlement() {
        assert!(!has_data_protection_keychain_entitlement());
    }
}
