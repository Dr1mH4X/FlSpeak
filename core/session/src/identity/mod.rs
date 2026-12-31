//! 多身份目录持久化、单槽损坏隔离、旧版幂等迁移与 TS3 `.ini` 导入。

pub mod ts3_ini;

use std::collections::HashSet;
use std::path::{Path, PathBuf};
use std::time::{SystemTime, UNIX_EPOCH};

use serde::{Deserialize, Serialize};
use tsclient_rs::{Identity, UidAlgorithm, generate_identity_sync, identity_from_string};
use zeroize::Zeroizing;

use crate::SessionError;
use crate::atomic_fs::{AtomicWriteOptions, write_atomic};
use crate::settings::UiSettings;
use crate::store::identity_path as legacy_identity_path;

pub use ts3_ini::{MAX_TS3_INI_BYTES, ParsedTs3Ini, Ts3IniError, parse_ts3_ini_file};

const IDENTITIES_DIR_NAME: &str = "identities";
const INDEX_FILE_NAME: &str = "index.json";
const IDENTITY_INDEX_SCHEMA_VERSION: u32 = 1;
const DEFAULT_IDENTITY_ID: &str = "default";
const MAX_IDENTITY_ID_LEN: usize = 64;

/// 新建身份时的默认安全等级，与 TeamSpeak 客户端默认量级一致。
pub(crate) const DEFAULT_IDENTITY_SECURITY_LEVEL: i32 = 8;

/// 跨边界暴露的单份身份公开摘要（绝不含私钥）。
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct IdentityView {
    pub id: String,
    pub nickname: String,
    /// TS3 SHA-1 UID；槽位损坏时为空字符串。
    pub sha1_uid: String,
    /// TS6 SHA-256 UID；槽位损坏时为空字符串。
    pub sha256_uid: String,
    /// 当前安全等级；槽位损坏时为 0。
    pub security_level: i32,
    /// 创建时间（Unix 毫秒）。
    pub created_at: u64,
    /// 对应 `<id>.key` 是否缺失或损坏（单槽隔离）。
    pub corrupted: bool,
}

/// 本地多身份列表权威快照。
#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub struct IdentityListView {
    pub active_identity_id: String,
    pub identities: Vec<IdentityView>,
    pub locked: bool,
}

/// TS3 `.ini` 导入只读预览结果（不含私钥）。
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Ts3IdentityImportPreview {
    pub sha1_uid: String,
    pub sha256_uid: String,
    pub security_level: i32,
    pub suggested_nickname: Option<String>,
    pub duplicate_identity_id: Option<String>,
}

/// 按 ID 查询身份密钥时的细分结果。
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum IdentityLookupError {
    NotFound,
    Corrupted,
}

/// 校验身份 ID 是否为安全的单段文件名（`1..=64` 个 ASCII 字母数字、`-` 或 `_`）。
pub fn is_safe_identity_id(id: &str) -> bool {
    !id.is_empty()
        && id.len() <= MAX_IDENTITY_ID_LEN
        && id
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || b == b'-' || b == b'_')
}

pub(crate) fn identities_dir(store_path: &Path) -> PathBuf {
    store_path.with_file_name(IDENTITIES_DIR_NAME)
}

pub(crate) fn index_path(store_path: &Path) -> PathBuf {
    identities_dir(store_path).join(INDEX_FILE_NAME)
}

pub(crate) fn key_path(store_path: &Path, id: &str) -> Option<PathBuf> {
    if store_path.as_os_str().is_empty() || !is_safe_identity_id(id) {
        return None;
    }
    Some(identities_dir(store_path).join(format!("{id}.key")))
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
struct IdentityIndexFile {
    schema_version: u32,
    active_identity_id: String,
    identities: Vec<IdentityIndexEntry>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
struct IdentityIndexEntry {
    id: String,
    nickname: String,
    created_at: u64,
}

struct IdentitySlot {
    id: String,
    nickname: String,
    created_at: u64,
    /// `Ok(Identity)` 表示健康；`Err(())` 表示 `<id>.key` 缺失或损坏，保留原文件供手工恢复。
    key: Result<Identity, ()>,
}

impl IdentitySlot {
    fn to_view(&self) -> IdentityView {
        match &self.key {
            Ok(identity) => IdentityView {
                id: self.id.clone(),
                nickname: self.nickname.clone(),
                sha1_uid: identity.uid(UidAlgorithm::Sha1),
                sha256_uid: identity.uid(UidAlgorithm::Sha256),
                security_level: identity.security_level() as i32,
                created_at: self.created_at,
                corrupted: false,
            },
            Err(()) => IdentityView {
                id: self.id.clone(),
                nickname: self.nickname.clone(),
                sha1_uid: String::new(),
                sha256_uid: String::new(),
                security_level: 0,
                created_at: self.created_at,
                corrupted: true,
            },
        }
    }
}

/// 串行由 Actor 独占的多身份存储。
pub(crate) struct IdentityStore {
    store_path: PathBuf,
    active_identity_id: String,
    slots: Vec<IdentitySlot>,
    locked: bool,
    lock_reason: Option<String>,
}

impl IdentityStore {
    /// 空路径单测使用的纯内存默认身份存储（不触碰磁盘）。
    pub(crate) fn in_memory_ephemeral() -> Self {
        let level = if cfg!(test) {
            0
        } else {
            DEFAULT_IDENTITY_SECURITY_LEVEL as u32
        };
        let identity = generate_identity_sync(level).expect("ephemeral identity generation");
        Self {
            store_path: PathBuf::new(),
            active_identity_id: DEFAULT_IDENTITY_ID.to_string(),
            slots: vec![IdentitySlot {
                id: DEFAULT_IDENTITY_ID.to_string(),
                nickname: UiSettings::DEFAULT_NICKNAME.to_string(),
                created_at: now_millis(),
                key: Ok(identity),
            }],
            locked: false,
            lock_reason: None,
        }
    }

    fn locked_store(store_path: PathBuf, reason: impl Into<String>) -> Self {
        let reason = reason.into();
        tracing::warn!(
            target: "session",
            reason = %reason,
            "identity store opened in locked mode; original files preserved"
        );
        Self {
            store_path,
            active_identity_id: String::new(),
            slots: Vec::new(),
            locked: true,
            lock_reason: Some(reason),
        }
    }

    /// 打开或幂等迁移多身份目录；损坏的 `index.json` 或旧版 `identity.json` 绝不覆盖。
    pub(crate) fn open(store_path: &Path, legacy_nickname: &str) -> Self {
        if store_path.as_os_str().is_empty() {
            return Self::in_memory_ephemeral();
        }
        let idx_path = index_path(store_path);
        let legacy_path = legacy_identity_path(store_path);

        if idx_path.exists() {
            return Self::open_existing_index(store_path, &idx_path, &legacy_path);
        }

        if legacy_path.exists() {
            return Self::migrate_legacy(store_path, &idx_path, &legacy_path, legacy_nickname);
        }

        Self::init_fresh(store_path, &idx_path, legacy_nickname)
    }

    fn open_existing_index(store_path: &Path, idx_path: &Path, legacy_path: &Path) -> Self {
        let index = match read_and_validate_index(idx_path) {
            Ok(index) => index,
            Err(reason) => return Self::locked_store(store_path.to_path_buf(), reason),
        };

        let mut slots = Vec::with_capacity(index.identities.len());
        let mut corrupted_count = 0usize;
        for entry in index.identities {
            let key = match key_path(store_path, &entry.id) {
                Some(path) => match read_key_file(&path) {
                    Ok(identity) => Ok(identity),
                    Err(reason) => {
                        corrupted_count += 1;
                        tracing::warn!(
                            target: "session",
                            identity_id = %entry.id,
                            reason = %reason,
                            "identity key slot is corrupted or missing; isolating slot without overwriting"
                        );
                        Err(())
                    }
                },
                None => {
                    corrupted_count += 1;
                    Err(())
                }
            };
            slots.push(IdentitySlot {
                id: entry.id,
                nickname: normalize_fallback_nickname(&entry.nickname),
                created_at: entry.created_at,
                key,
            });
        }

        let store = Self {
            store_path: store_path.to_path_buf(),
            active_identity_id: index.active_identity_id,
            slots,
            locked: false,
            lock_reason: None,
        };

        // 幂等续跑：若上次迁移写入 default.key 与 index.json 后在删除旧 identity.json 前崩溃，
        // 核对公钥与 offset 完全一致后再安全完成收尾清理。
        if legacy_path.exists() {
            if let Some(default_slot) = store.slots.iter().find(|s| s.id == DEFAULT_IDENTITY_ID)
                && let Ok(migrated) = &default_slot.key
                && let Ok(legacy_id) = read_key_file(legacy_path)
                && legacy_id.public_key() == migrated.public_key()
                && legacy_id.offset() == migrated.offset()
            {
                crate::media::migrate_legacy_self_avatar(store_path, DEFAULT_IDENTITY_ID);
                if let Err(err) = std::fs::remove_file(legacy_path)
                    && err.kind() != std::io::ErrorKind::NotFound
                {
                    tracing::warn!(
                        target: "session",
                        error = %err,
                        "failed to remove legacy identity.json during idempotent migration recovery"
                    );
                } else {
                    tracing::info!(
                        target: "session",
                        "completed idempotent cleanup of legacy identity.json"
                    );
                }
            } else {
                tracing::warn!(
                    target: "session",
                    "legacy identity.json still exists alongside identities/index.json without matching default key; keeping untouched"
                );
            }
        } else if store.slots.iter().any(|s| s.id == DEFAULT_IDENTITY_ID) {
            crate::media::migrate_legacy_self_avatar(store_path, DEFAULT_IDENTITY_ID);
        }

        tracing::info!(
            target: "session",
            identities = store.slots.len(),
            corrupted = corrupted_count,
            active_identity_id = %store.active_identity_id,
            "loaded identity store"
        );
        store
    }

    fn migrate_legacy(
        store_path: &Path,
        idx_path: &Path,
        legacy_path: &Path,
        legacy_nickname: &str,
    ) -> Self {
        let legacy_identity = match read_key_file(legacy_path) {
            Ok(identity) => identity,
            Err(reason) => {
                return Self::locked_store(
                    store_path.to_path_buf(),
                    format!("legacy identity.json is invalid: {reason}"),
                );
            }
        };

        let Some(default_key_path) = key_path(store_path, DEFAULT_IDENTITY_ID) else {
            return Self::locked_store(
                store_path.to_path_buf(),
                "failed to resolve default identity key path",
            );
        };

        // 幂等检查：若 default.key 已存在且内容与旧文件公钥和 offset 一致，无需重写；否则原子写并读回校验。
        let already_matches = default_key_path.exists()
            && read_key_file(&default_key_path).is_ok_and(|existing| {
                existing.public_key() == legacy_identity.public_key()
                    && existing.offset() == legacy_identity.offset()
            });
        if !already_matches
            && let Err(err) = save_key_atomic_and_verify(&default_key_path, &legacy_identity)
        {
            return Self::locked_store(
                store_path.to_path_buf(),
                format!("failed to persist migrated default identity key: {err}"),
            );
        }

        let nickname = normalize_fallback_nickname(legacy_nickname);
        let created_at = now_millis();
        let index = IdentityIndexFile {
            schema_version: IDENTITY_INDEX_SCHEMA_VERSION,
            active_identity_id: DEFAULT_IDENTITY_ID.to_string(),
            identities: vec![IdentityIndexEntry {
                id: DEFAULT_IDENTITY_ID.to_string(),
                nickname: nickname.clone(),
                created_at,
            }],
        };

        if let Err(err) = save_index_atomic_and_verify(idx_path, &index) {
            return Self::locked_store(
                store_path.to_path_buf(),
                format!("failed to persist migrated identity index: {err}"),
            );
        }

        // 再次读回 default.key 确认公钥与 offset 与旧文件一致后才删除旧文件。
        match read_key_file(&default_key_path) {
            Ok(verified)
                if verified.public_key() == legacy_identity.public_key()
                    && verified.offset() == legacy_identity.offset() => {}
            _ => {
                return Self::locked_store(
                    store_path.to_path_buf(),
                    "migrated default key failed post-write verification",
                );
            }
        }

        crate::media::migrate_legacy_self_avatar(store_path, DEFAULT_IDENTITY_ID);

        if let Err(err) = std::fs::remove_file(legacy_path)
            && err.kind() != std::io::ErrorKind::NotFound
        {
            tracing::warn!(
                target: "session",
                error = %err,
                "migrated identity but failed to remove legacy identity.json"
            );
        }

        tracing::info!(
            target: "session",
            level = legacy_identity.security_level(),
            "migrated legacy identity.json into identities/"
        );

        Self {
            store_path: store_path.to_path_buf(),
            active_identity_id: DEFAULT_IDENTITY_ID.to_string(),
            slots: vec![IdentitySlot {
                id: DEFAULT_IDENTITY_ID.to_string(),
                nickname,
                created_at,
                key: Ok(legacy_identity),
            }],
            locked: false,
            lock_reason: None,
        }
    }

    fn init_fresh(store_path: &Path, idx_path: &Path, legacy_nickname: &str) -> Self {
        let identity = match generate_identity_sync(DEFAULT_IDENTITY_SECURITY_LEVEL as u32) {
            Ok(identity) => identity,
            Err(err) => {
                return Self::locked_store(
                    store_path.to_path_buf(),
                    format!("failed to generate initial default identity: {err}"),
                );
            }
        };
        let Some(default_key_path) = key_path(store_path, DEFAULT_IDENTITY_ID) else {
            return Self::locked_store(
                store_path.to_path_buf(),
                "failed to resolve default identity key path",
            );
        };
        if let Err(err) = save_key_atomic_and_verify(&default_key_path, &identity) {
            return Self::locked_store(
                store_path.to_path_buf(),
                format!("failed to persist initial default identity key: {err}"),
            );
        }

        let nickname = normalize_fallback_nickname(legacy_nickname);
        let created_at = now_millis();
        let index = IdentityIndexFile {
            schema_version: IDENTITY_INDEX_SCHEMA_VERSION,
            active_identity_id: DEFAULT_IDENTITY_ID.to_string(),
            identities: vec![IdentityIndexEntry {
                id: DEFAULT_IDENTITY_ID.to_string(),
                nickname: nickname.clone(),
                created_at,
            }],
        };

        if let Err(err) = save_index_atomic_and_verify(idx_path, &index) {
            return Self::locked_store(
                store_path.to_path_buf(),
                format!("failed to persist initial identity index: {err}"),
            );
        }

        tracing::info!(
            target: "session",
            level = identity.security_level(),
            "generated initial default identity"
        );

        Self {
            store_path: store_path.to_path_buf(),
            active_identity_id: DEFAULT_IDENTITY_ID.to_string(),
            slots: vec![IdentitySlot {
                id: DEFAULT_IDENTITY_ID.to_string(),
                nickname,
                created_at,
                key: Ok(identity),
            }],
            locked: false,
            lock_reason: None,
        }
    }

    pub(crate) fn is_locked(&self) -> bool {
        self.locked
    }

    pub(crate) fn active_identity_id(&self) -> &str {
        &self.active_identity_id
    }

    pub(crate) fn active_nickname(&self) -> Option<&str> {
        self.slots
            .iter()
            .find(|slot| slot.id == self.active_identity_id)
            .map(|slot| slot.nickname.as_str())
    }

    pub(crate) fn count(&self) -> usize {
        self.slots.len()
    }

    pub(crate) fn contains(&self, id: &str) -> bool {
        self.slots.iter().any(|slot| slot.id == id)
    }

    pub(crate) fn get_identity(&self, id: &str) -> Result<Identity, IdentityLookupError> {
        let slot = self
            .slots
            .iter()
            .find(|slot| slot.id == id)
            .ok_or(IdentityLookupError::NotFound)?;
        slot.key
            .clone()
            .map_err(|()| IdentityLookupError::Corrupted)
    }

    pub(crate) fn find_by_public_key(&self, public_key_base64: &str) -> Option<&str> {
        self.slots.iter().find_map(|slot| {
            slot.key
                .as_ref()
                .ok()
                .filter(|id| id.public_key() == public_key_base64)
                .map(|_| slot.id.as_str())
        })
    }

    pub(crate) fn view(&self) -> IdentityListView {
        IdentityListView {
            active_identity_id: self.active_identity_id.clone(),
            identities: self.slots.iter().map(IdentitySlot::to_view).collect(),
            locked: self.locked,
        }
    }

    pub(crate) fn preview_ts3_import(&self, parsed: &ParsedTs3Ini) -> Ts3IdentityImportPreview {
        let duplicate_identity_id = self
            .find_by_public_key(parsed.identity.public_key())
            .map(str::to_string);
        Ts3IdentityImportPreview {
            sha1_uid: parsed.identity.uid(UidAlgorithm::Sha1),
            sha256_uid: parsed.identity.uid(UidAlgorithm::Sha256),
            security_level: parsed.identity.security_level() as i32,
            suggested_nickname: parsed.suggested_nickname.clone(),
            duplicate_identity_id,
        }
    }

    pub(crate) fn create_identity(
        &mut self,
        nickname: String,
        set_active: bool,
    ) -> Result<IdentityView, SessionError> {
        self.ensure_unlocked()?;
        let normalized_nickname = resolve_identity_nickname(&nickname)?;
        let identity = generate_identity_sync(DEFAULT_IDENTITY_SECURITY_LEVEL as u32)
            .map_err(|err| SessionError::Storage(err.to_string()))?;
        self.insert_new_identity(identity, normalized_nickname, set_active)
    }

    pub(crate) fn import_identity(
        &mut self,
        parsed: ParsedTs3Ini,
        nickname_override: Option<String>,
        set_active: bool,
    ) -> Result<IdentityView, SessionError> {
        self.ensure_unlocked()?;
        if let Some(existing_id) = self.find_by_public_key(parsed.identity.public_key()) {
            return Err(SessionError::IdentityAlreadyExists {
                existing_id: existing_id.to_string(),
            });
        }
        let normalized_nickname = resolve_import_nickname(
            nickname_override.as_deref(),
            parsed.suggested_nickname.as_deref(),
        )?;
        self.insert_new_identity(parsed.identity, normalized_nickname, set_active)
    }

    fn insert_new_identity(
        &mut self,
        identity: Identity,
        nickname: String,
        set_active: bool,
    ) -> Result<IdentityView, SessionError> {
        let id = self.allocate_unique_id();
        let created_at = now_millis();

        let new_entry = IdentityIndexEntry {
            id: id.clone(),
            nickname: nickname.clone(),
            created_at,
        };
        let mut next_index = self.build_index_file();
        next_index.identities.push(new_entry);
        if set_active {
            next_index.active_identity_id = id.clone();
        }

        if !self.store_path.as_os_str().is_empty() {
            let k_path = key_path(&self.store_path, &id)
                .ok_or_else(|| SessionError::Storage("invalid generated identity id".into()))?;
            save_key_atomic_and_verify(&k_path, &identity).map_err(SessionError::Storage)?;
            if let Err(err) =
                save_index_atomic_and_verify(&index_path(&self.store_path), &next_index)
            {
                if let Err(cleanup_err) = std::fs::remove_file(&k_path)
                    && cleanup_err.kind() != std::io::ErrorKind::NotFound
                {
                    tracing::warn!(
                        target: "session",
                        identity_id = %id,
                        error = %cleanup_err,
                        "failed to clean up identity key file after index save failure"
                    );
                }
                return Err(SessionError::Storage(err));
            }
        }

        let slot = IdentitySlot {
            id: id.clone(),
            nickname,
            created_at,
            key: Ok(identity),
        };
        let view = slot.to_view();
        self.slots.push(slot);
        if set_active {
            self.active_identity_id = id;
        }
        Ok(view)
    }

    pub(crate) fn set_active_identity(&mut self, id: &str) -> Result<String, SessionError> {
        self.ensure_unlocked()?;
        let slot = self
            .slots
            .iter()
            .find(|slot| slot.id == id)
            .ok_or_else(|| SessionError::IdentityNotFound(id.to_string()))?;
        if slot.key.is_err() {
            return Err(SessionError::IdentityCorrupted(id.to_string()));
        }
        let nickname = slot.nickname.clone();
        if self.active_identity_id == id {
            return Ok(nickname);
        }

        let mut next_index = self.build_index_file();
        next_index.active_identity_id = id.to_string();
        if !self.store_path.as_os_str().is_empty() {
            save_index_atomic_and_verify(&index_path(&self.store_path), &next_index)
                .map_err(SessionError::Storage)?;
        }
        self.active_identity_id = id.to_string();
        Ok(nickname)
    }

    pub(crate) fn rename_identity(
        &mut self,
        id: &str,
        nickname: &str,
    ) -> Result<IdentityView, SessionError> {
        self.ensure_unlocked()?;
        let valid = resolve_identity_nickname(nickname)?;
        let Some(pos) = self.slots.iter().position(|slot| slot.id == id) else {
            return Err(SessionError::IdentityNotFound(id.to_string()));
        };
        if self.slots[pos].nickname == valid {
            return Ok(self.slots[pos].to_view());
        }

        let mut next_index = self.build_index_file();
        if let Some(entry) = next_index.identities.iter_mut().find(|e| e.id == id) {
            entry.nickname = valid.clone();
        }
        if !self.store_path.as_os_str().is_empty() {
            save_index_atomic_and_verify(&index_path(&self.store_path), &next_index)
                .map_err(SessionError::Storage)?;
        }
        self.slots[pos].nickname = valid;
        Ok(self.slots[pos].to_view())
    }

    /// 删除指定身份槽位：返回删除后激活身份是否发生了切换（以及新的激活昵称）。
    pub(crate) fn delete_identity(&mut self, id: &str) -> Result<Option<String>, SessionError> {
        self.ensure_unlocked()?;
        if !self.contains(id) {
            return Err(SessionError::IdentityNotFound(id.to_string()));
        }
        if self.slots.len() <= 1 {
            return Err(SessionError::IdentityIsLast);
        }

        let active_changed = self.active_identity_id == id;
        let next_active_id = if active_changed {
            self.slots
                .iter()
                .find(|s| s.id != id && s.key.is_ok())
                .or_else(|| self.slots.iter().find(|s| s.id != id))
                .map(|s| s.id.clone())
                .ok_or(SessionError::IdentityIsLast)?
        } else {
            self.active_identity_id.clone()
        };

        let mut next_index = self.build_index_file();
        next_index.identities.retain(|entry| entry.id != id);
        next_index.active_identity_id = next_active_id.clone();

        if !self.store_path.as_os_str().is_empty() {
            // 先落盘移除索引，再删密钥文件；避免删除密钥后写索引失败留下幽灵损坏槽位。
            save_index_atomic_and_verify(&index_path(&self.store_path), &next_index)
                .map_err(SessionError::Storage)?;
            if let Some(k_path) = key_path(&self.store_path, id)
                && let Err(err) = std::fs::remove_file(&k_path)
                && err.kind() != std::io::ErrorKind::NotFound
            {
                tracing::warn!(
                    target: "session",
                    identity_id = %id,
                    error = %err,
                    "failed to remove deleted identity key file"
                );
            }
        }

        self.slots.retain(|slot| slot.id != id);
        self.active_identity_id = next_active_id;
        Ok(active_changed.then(|| {
            self.active_nickname()
                .unwrap_or(UiSettings::DEFAULT_NICKNAME)
                .to_string()
        }))
    }

    /// 由 Actor 在安全等级提升完成后串行提交升级结果：校验存在与公钥一致后原子写盘并读回核验。
    pub(crate) fn commit_upgraded_identity(
        &mut self,
        id: &str,
        upgraded: Identity,
    ) -> Result<i32, SessionError> {
        self.ensure_unlocked()?;
        let Some(pos) = self.slots.iter().position(|slot| slot.id == id) else {
            return Err(SessionError::IdentityNotFound(id.to_string()));
        };
        let Ok(current) = &self.slots[pos].key else {
            return Err(SessionError::IdentityCorrupted(id.to_string()));
        };
        if current.public_key() != upgraded.public_key() {
            return Err(SessionError::Storage(
                "upgraded identity public key does not match target slot".into(),
            ));
        }

        if !self.store_path.as_os_str().is_empty() {
            let k_path = key_path(&self.store_path, id)
                .ok_or_else(|| SessionError::Storage("invalid identity id".into()))?;
            save_key_atomic_and_verify(&k_path, &upgraded).map_err(SessionError::Storage)?;
        }

        let level = upgraded.security_level() as i32;
        self.slots[pos].key = Ok(upgraded);
        Ok(level)
    }

    pub(crate) fn ensure_unlocked(&self) -> Result<(), SessionError> {
        if self.locked {
            return Err(SessionError::IdentityStoreLocked(
                self.lock_reason
                    .clone()
                    .unwrap_or_else(|| "identity store is locked".to_string()),
            ));
        }
        Ok(())
    }

    fn allocate_unique_id(&self) -> String {
        loop {
            let candidate = format!("id-{:016x}", rand::random::<u64>());
            if is_safe_identity_id(&candidate) && !self.contains(&candidate) {
                return candidate;
            }
        }
    }

    fn build_index_file(&self) -> IdentityIndexFile {
        IdentityIndexFile {
            schema_version: IDENTITY_INDEX_SCHEMA_VERSION,
            active_identity_id: self.active_identity_id.clone(),
            identities: self
                .slots
                .iter()
                .map(|slot| IdentityIndexEntry {
                    id: slot.id.clone(),
                    nickname: slot.nickname.clone(),
                    created_at: slot.created_at,
                })
                .collect(),
        }
    }
}

fn normalize_fallback_nickname(raw: &str) -> String {
    let trimmed = raw.trim();
    if trimmed.is_empty() {
        UiSettings::DEFAULT_NICKNAME.to_string()
    } else if server::validate_client_nickname(trimmed).is_ok() {
        trimmed.to_string()
    } else {
        UiSettings::DEFAULT_NICKNAME.to_string()
    }
}

/// 校验并归一化身份昵称：空串或全空白回退占位昵称，非空须满足 `3..=30` 字符。
pub(crate) fn resolve_identity_nickname(raw: &str) -> Result<String, SessionError> {
    let trimmed = raw.trim();
    if trimmed.is_empty() {
        return Ok(UiSettings::DEFAULT_NICKNAME.to_string());
    }
    server::validate_client_nickname(trimmed)
        .map(str::to_string)
        .map_err(|_| SessionError::InvalidParameterSize)
}

fn resolve_import_nickname(
    explicit: Option<&str>,
    suggested: Option<&str>,
) -> Result<String, SessionError> {
    if let Some(raw) = explicit {
        return resolve_identity_nickname(raw);
    }
    if let Some(raw) = suggested
        && let Ok(valid) = server::validate_client_nickname(raw)
    {
        return Ok(valid.to_string());
    }
    Ok(UiSettings::DEFAULT_NICKNAME.to_string())
}

fn read_and_validate_index(path: &Path) -> Result<IdentityIndexFile, String> {
    let raw = std::fs::read_to_string(path)
        .map_err(|err| format!("failed to read identity index: {err}"))?;
    let index: IdentityIndexFile =
        serde_json::from_str(&raw).map_err(|_| "identity index JSON is malformed".to_string())?;
    if index.schema_version == 0 || index.schema_version > IDENTITY_INDEX_SCHEMA_VERSION {
        return Err(format!(
            "unsupported identity index schemaVersion {}",
            index.schema_version
        ));
    }
    if index.identities.is_empty() {
        return Err("identity index contains no entries".to_string());
    }
    let mut seen = HashSet::with_capacity(index.identities.len());
    for entry in &index.identities {
        if !is_safe_identity_id(&entry.id) {
            return Err("identity index contains an invalid identity id".to_string());
        }
        if !seen.insert(entry.id.as_str()) {
            return Err("identity index contains duplicate identity ids".to_string());
        }
    }
    if !seen.contains(index.active_identity_id.as_str()) {
        return Err("identity index activeIdentityId does not match any entry".to_string());
    }
    Ok(index)
}

fn read_key_file(path: &Path) -> Result<Identity, String> {
    let raw = Zeroizing::new(
        std::fs::read_to_string(path)
            .map_err(|err| format!("failed to read identity key file ({})", err.kind()))?,
    );
    identity_from_string(raw.trim()).map_err(|_| "identity key file is invalid".to_string())
}

fn save_key_atomic_and_verify(path: &Path, identity: &Identity) -> Result<(), String> {
    let exported = Zeroizing::new(identity.export());
    write_atomic(path, exported.as_bytes(), AtomicWriteOptions::SENSITIVE)
        .map_err(|err| err.to_string())?;
    let verified = read_key_file(path)?;
    if verified.public_key() != identity.public_key() || verified.offset() != identity.offset() {
        return Err("identity key read-back verification failed".to_string());
    }
    Ok(())
}

fn save_index_atomic_and_verify(path: &Path, index: &IdentityIndexFile) -> Result<(), String> {
    let serialized = serde_json::to_vec_pretty(index)
        .map_err(|err| format!("failed to serialize identity index: {err}"))?;
    write_atomic(path, &serialized, AtomicWriteOptions::SENSITIVE)
        .map_err(|err| err.to_string())?;
    let verified = read_and_validate_index(path)?;
    if verified != *index {
        return Err("identity index read-back verification failed".to_string());
    }
    Ok(())
}

fn now_millis() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|duration| duration.as_millis() as u64)
        .unwrap_or(0)
}

#[cfg(test)]
mod tests {
    use super::*;

    const PNG_HEADER: [u8; 16] = [
        0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44,
        0x52,
    ];

    fn temp_store(label: &str) -> (PathBuf, PathBuf) {
        let dir = std::env::temp_dir().join(format!(
            "flspeak-identity-store-{label}-{:x}",
            rand::random::<u64>()
        ));
        std::fs::create_dir_all(&dir).unwrap();
        let store_path = dir.join("preferences.json");
        (dir, store_path)
    }

    #[test]
    fn validates_safe_identity_ids() {
        assert!(is_safe_identity_id("default"));
        assert!(is_safe_identity_id("id-0123456789abcdef"));
        assert!(is_safe_identity_id("Work_Profile-1"));
        assert!(is_safe_identity_id(&"a".repeat(64)));

        for bad in [
            "",
            ".",
            "..",
            "../evil",
            "a/b",
            r"a\b",
            "a.b",
            "has space",
            "bad\0id",
            &"a".repeat(65),
        ] {
            assert!(!is_safe_identity_id(bad), "must reject {bad:?}");
        }
    }

    #[test]
    fn fresh_install_generates_level_8_default_identity_with_0600_permissions() {
        let (dir, store_path) = temp_store("fresh");
        let store = IdentityStore::open(&store_path, "  ");
        assert!(!store.is_locked());
        let view = store.view();
        assert_eq!(view.active_identity_id, DEFAULT_IDENTITY_ID);
        assert_eq!(view.identities.len(), 1);
        assert_eq!(view.identities[0].id, DEFAULT_IDENTITY_ID);
        assert_eq!(view.identities[0].nickname, UiSettings::DEFAULT_NICKNAME);
        assert!(view.identities[0].security_level >= DEFAULT_IDENTITY_SECURITY_LEVEL);
        assert!(!view.identities[0].corrupted);
        assert!(!view.identities[0].sha1_uid.is_empty());
        assert!(!view.identities[0].sha256_uid.is_empty());

        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            let key_mode = std::fs::metadata(key_path(&store_path, DEFAULT_IDENTITY_ID).unwrap())
                .unwrap()
                .permissions()
                .mode()
                & 0o777;
            let idx_mode = std::fs::metadata(index_path(&store_path))
                .unwrap()
                .permissions()
                .mode()
                & 0o777;
            assert_eq!(key_mode, 0o600);
            assert_eq!(idx_mode, 0o600);
        }

        // Reload yields identical key and UIDs.
        let reloaded = IdentityStore::open(&store_path, "Ignored");
        assert_eq!(
            reloaded.view().identities[0].sha1_uid,
            view.identities[0].sha1_uid
        );
        assert_eq!(
            reloaded.view().identities[0].sha256_uid,
            view.identities[0].sha256_uid
        );

        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn migrates_legacy_identity_and_avatar_and_recovers_idempotently_after_crash() {
        let (dir, store_path) = temp_store("migrate");
        let legacy_id = generate_identity_sync(8).unwrap();
        let legacy_file = legacy_identity_path(&store_path);
        std::fs::write(&legacy_file, legacy_id.export()).unwrap();
        let legacy_avatar = dir.join("identity-avatar.bin");
        std::fs::write(&legacy_avatar, PNG_HEADER).unwrap();

        // Simulate crash after default.key was written, before index.json existed.
        let def_key = key_path(&store_path, DEFAULT_IDENTITY_ID).unwrap();
        save_key_atomic_and_verify(&def_key, &legacy_id).unwrap();
        assert!(!index_path(&store_path).exists());

        let store = IdentityStore::open(&store_path, "VeteranUser");
        assert!(!store.is_locked());
        assert_eq!(store.active_identity_id(), DEFAULT_IDENTITY_ID);
        assert_eq!(store.active_nickname(), Some("VeteranUser"));
        assert_eq!(
            store.get_identity(DEFAULT_IDENTITY_ID).unwrap().export(),
            legacy_id.export()
        );
        assert!(
            !legacy_file.exists(),
            "legacy identity.json should be removed after verification"
        );
        assert!(
            !legacy_avatar.exists(),
            "legacy avatar should be moved to slot"
        );
        assert_eq!(
            crate::media::load_self_avatar_snapshot(&store_path, DEFAULT_IDENTITY_ID),
            Some(PNG_HEADER.to_vec())
        );

        // Simulate crash after index.json was written, before legacy identity.json was deleted.
        std::fs::write(&legacy_file, legacy_id.export()).unwrap();
        let recovered = IdentityStore::open(&store_path, "OtherNick");
        assert!(!recovered.is_locked());
        assert!(!legacy_file.exists());
        assert_eq!(recovered.active_nickname(), Some("VeteranUser"));

        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn corrupt_legacy_or_corrupt_index_locks_store_without_overwriting() {
        let (dir1, store_path1) = temp_store("corrupt-legacy");
        let legacy_file = legacy_identity_path(&store_path1);
        std::fs::write(&legacy_file, b"corrupt-legacy-keep-me").unwrap();

        let mut locked = IdentityStore::open(&store_path1, "Alice");
        assert!(locked.is_locked());
        assert!(!index_path(&store_path1).exists());
        assert_eq!(
            std::fs::read(&legacy_file).unwrap(),
            b"corrupt-legacy-keep-me"
        );
        assert!(matches!(
            locked.create_identity("Bob".into(), false),
            Err(SessionError::IdentityStoreLocked(_))
        ));
        let _ = std::fs::remove_dir_all(&dir1);

        let (dir2, store_path2) = temp_store("corrupt-index");
        let idx = index_path(&store_path2);
        std::fs::create_dir_all(idx.parent().unwrap()).unwrap();
        std::fs::write(&idx, b"{broken json").unwrap();

        let locked2 = IdentityStore::open(&store_path2, "Alice");
        assert!(locked2.is_locked());
        assert_eq!(std::fs::read(&idx).unwrap(), b"{broken json");
        let _ = std::fs::remove_dir_all(&dir2);
    }

    #[test]
    fn single_corrupt_key_slot_is_isolated_without_affecting_healthy_slots() {
        let (dir, store_path) = temp_store("slot-isolation");
        let mut store = IdentityStore::open(&store_path, "Primary");
        let second = store.create_identity("Secondary".into(), false).unwrap();

        let bad_key_path = key_path(&store_path, &second.id).unwrap();
        std::fs::write(&bad_key_path, b"damaged-key-preserve").unwrap();

        let mut reloaded = IdentityStore::open(&store_path, "Primary");
        assert!(!reloaded.is_locked());
        let view = reloaded.view();
        assert_eq!(view.identities.len(), 2);
        assert!(!view.identities[0].corrupted);
        assert!(view.identities[1].corrupted);
        assert!(view.identities[1].sha1_uid.is_empty());
        assert_eq!(view.identities[1].security_level, 0);
        // Damaged file must never be overwritten.
        assert_eq!(
            std::fs::read(&bad_key_path).unwrap(),
            b"damaged-key-preserve"
        );
        // Cannot activate corrupted slot.
        assert!(matches!(
            reloaded.set_active_identity(&second.id),
            Err(SessionError::IdentityCorrupted(_))
        ));
        // Lookup distinguishes corrupted vs missing.
        assert_eq!(
            reloaded.get_identity(&second.id).unwrap_err(),
            IdentityLookupError::Corrupted
        );
        assert_eq!(
            reloaded.get_identity("missing-id").unwrap_err(),
            IdentityLookupError::NotFound
        );
        // Healthy default identity remains usable.
        assert!(reloaded.get_identity(DEFAULT_IDENTITY_ID).is_ok());

        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn crud_duplicate_public_key_rejection_and_upgrade_commit_work() {
        let (dir, store_path) = temp_store("crud");
        let mut store = IdentityStore::open(&store_path, "MainUser");

        // Create with blank nickname falls back to FlSpeakUser; invalid short non-empty rejects.
        assert!(matches!(
            store.create_identity("ab".into(), false),
            Err(SessionError::InvalidParameterSize)
        ));
        let fallback_created = store.create_identity("   ".into(), true).unwrap();
        assert_eq!(fallback_created.nickname, UiSettings::DEFAULT_NICKNAME);
        assert_eq!(store.active_identity_id(), fallback_created.id);
        let reloaded_active = IdentityStore::open(&store_path, "Ignored");
        assert_eq!(reloaded_active.active_identity_id(), fallback_created.id);
        store.set_active_identity(DEFAULT_IDENTITY_ID).unwrap();

        // Import from TS3 ini works, respects explicit blank clearing, and detects duplicate public key.
        let external = generate_identity_sync(0).unwrap();
        let ini_text = ts3_ini::encode_ts3_ini(&external, Some("ImportedNick"), 0);
        let parsed1 = ts3_ini::parse_ts3_ini_bytes(ini_text.as_bytes()).unwrap();
        let preview1 = store.preview_ts3_import(&parsed1);
        assert_eq!(preview1.duplicate_identity_id, None);
        assert_eq!(preview1.suggested_nickname.as_deref(), Some("ImportedNick"));

        let imported = store.import_identity(parsed1, None, false).unwrap();
        assert_eq!(imported.nickname, "ImportedNick");
        assert_eq!(imported.sha1_uid, external.uid(UidAlgorithm::Sha1));
        assert_eq!(store.active_identity_id(), DEFAULT_IDENTITY_ID);

        let external_blank = generate_identity_sync(0).unwrap();
        let ini_blank = ts3_ini::encode_ts3_ini(&external_blank, Some("SuggestedIgnored"), 0);
        let parsed_blank = ts3_ini::parse_ts3_ini_bytes(ini_blank.as_bytes()).unwrap();
        let imported_blank = store
            .import_identity(parsed_blank, Some("   ".into()), true)
            .unwrap();
        assert_eq!(imported_blank.nickname, UiSettings::DEFAULT_NICKNAME);
        assert_eq!(store.active_identity_id(), imported_blank.id);
        store.delete_identity(&imported_blank.id).unwrap();
        assert_eq!(store.active_identity_id(), DEFAULT_IDENTITY_ID);

        let parsed2 = ts3_ini::parse_ts3_ini_bytes(ini_text.as_bytes()).unwrap();
        let preview2 = store.preview_ts3_import(&parsed2);
        assert_eq!(
            preview2.duplicate_identity_id.as_deref(),
            Some(imported.id.as_str())
        );
        assert!(matches!(
            store.import_identity(parsed2, Some("AnotherName".into()), false),
            Err(SessionError::IdentityAlreadyExists { ref existing_id }) if existing_id == &imported.id
        ));

        // Rename supports blank fallback to FlSpeakUser while rejecting invalid non-empty length.
        assert!(matches!(
            store.rename_identity(&imported.id, "ab"),
            Err(SessionError::InvalidParameterSize)
        ));
        let blank_renamed = store.rename_identity(&imported.id, "   ").unwrap();
        assert_eq!(blank_renamed.nickname, UiSettings::DEFAULT_NICKNAME);
        let renamed = store
            .rename_identity(&imported.id, "  GuildOfficer  ")
            .unwrap();
        assert_eq!(renamed.nickname, "GuildOfficer");
        assert_eq!(
            store.set_active_identity(&imported.id).unwrap(),
            "GuildOfficer"
        );
        assert_eq!(store.active_identity_id(), imported.id);

        // Commit upgraded identity updates key file and level while rejecting mismatched key.
        let wrong_key = generate_identity_sync(0).unwrap();
        assert!(matches!(
            store.commit_upgraded_identity(&imported.id, wrong_key),
            Err(SessionError::Storage(_))
        ));
        let rt = tokio::runtime::Builder::new_current_thread()
            .build()
            .unwrap();
        let target_id = store.get_identity(&imported.id).unwrap();
        let new_level = (target_id.security_level() + 2).min(12);
        let upgraded = rt
            .block_on(target_id.upgrade_to_level(new_level, None))
            .unwrap();
        let committed = store
            .commit_upgraded_identity(&imported.id, upgraded.clone())
            .unwrap();
        assert!(committed >= new_level as i32);
        assert_eq!(
            store.get_identity(&imported.id).unwrap().offset(),
            upgraded.offset()
        );

        // Delete active identity switches active to remaining healthy slot; deleting last fails.
        let switched_nick = store.delete_identity(&imported.id).unwrap();
        assert_eq!(switched_nick.as_deref(), Some("MainUser"));
        assert!(!key_path(&store_path, &imported.id).unwrap().exists());
        store.delete_identity(&fallback_created.id).unwrap();
        assert!(matches!(
            store.delete_identity(DEFAULT_IDENTITY_ID),
            Err(SessionError::IdentityIsLast)
        ));

        let _ = std::fs::remove_dir_all(&dir);
    }
}
