//! 档案、身份与消息历史持久化。文件路径由上层给出，本层不猜默认位置。

use std::collections::{HashMap, VecDeque};
use std::path::{Path, PathBuf};

use serde::{Deserialize, Serialize};
use tokio::io::AsyncWriteExt;
use tsclient_rs::{Identity, generateIdentity, identityFromString};

use crate::{HISTORY_MAX_SHARDS_PER_SERVER, HISTORY_SHARD_SIZE, TextMessageView};

/// 生成身份时的安全等级，与 TeamSpeak 客户端默认量级一致。
const IDENTITY_SECURITY_LEVEL: i32 = 8;

/// 每条记录行索引占用的低位宽度（20 位支持单分片百万行，同时保证游标远小于 JS/Dart 安全整数上限）。
const HISTORY_CURSOR_LINE_BITS: u32 = 20;
const HISTORY_CURSOR_LINE_MASK: u64 = (1u64 << HISTORY_CURSOR_LINE_BITS) - 1;
const HISTORY_SHARD_PREFIX: &str = "seg-";
const HISTORY_SHARD_SUFFIX: &str = ".jsonl";

pub fn identity_path(store_path: &Path) -> PathBuf {
    store_path.with_file_name("identity.json")
}

pub fn history_path(store_path: &Path) -> PathBuf {
    store_path.with_file_name("messages.jsonl")
}

pub fn history_dir(store_path: &Path) -> PathBuf {
    store_path.with_file_name("history")
}

fn server_history_dir(root: &Path, server_id: &str) -> PathBuf {
    let digest = ring::digest::digest(&ring::digest::SHA256, server_id.as_bytes());
    let mut hex = String::with_capacity(32);
    for byte in &digest.as_ref()[..16] {
        use std::fmt::Write;
        let _ = write!(&mut hex, "{byte:02x}");
    }
    root.join(hex)
}

fn shard_file_path(dir: &Path, shard_id: u64) -> PathBuf {
    dir.join(format!(
        "{HISTORY_SHARD_PREFIX}{shard_id:06}{HISTORY_SHARD_SUFFIX}"
    ))
}

fn parse_shard_id(name: &str) -> Option<u64> {
    let inner = name
        .strip_prefix(HISTORY_SHARD_PREFIX)?
        .strip_suffix(HISTORY_SHARD_SUFFIX)?;
    inner.parse::<u64>().ok().filter(|&id| id > 0)
}

pub fn encode_history_cursor(shard_id: u64, line_index: usize) -> u64 {
    (shard_id << HISTORY_CURSOR_LINE_BITS) | ((line_index as u64) & HISTORY_CURSOR_LINE_MASK)
}

pub fn decode_history_cursor(cursor: u64) -> (u64, usize) {
    (
        cursor >> HISTORY_CURSOR_LINE_BITS,
        (cursor & HISTORY_CURSOR_LINE_MASK) as usize,
    )
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum HistoryScopeFilter {
    All,
    Channel(u64),
    Server,
    Direct(String),
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct HistoryPage {
    pub messages: Vec<TextMessageView>,
    pub has_more: bool,
    pub oldest_cursor: Option<u64>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
struct HistoryEntry {
    server_id: String,
    at: u64,
    from: String,
    from_uid: String,
    #[serde(default)]
    from_id: i32,
    message: String,
    target_mode: i32,
    target_id: u64,
    #[serde(default)]
    peer_uid: String,
    #[serde(default)]
    from_self: bool,
}

impl HistoryEntry {
    fn new(server_id: &str, message: &TextMessageView) -> Self {
        Self {
            server_id: server_id.to_string(),
            at: message.at,
            from: message.from.clone(),
            from_uid: message.from_uid.clone(),
            from_id: message.from_id,
            message: message.message.clone(),
            target_mode: message.target_mode,
            target_id: message.target_id,
            peer_uid: message.peer_uid.clone(),
            from_self: message.from_self,
        }
    }

    fn matches_filter(&self, filter: &HistoryScopeFilter) -> bool {
        match filter {
            HistoryScopeFilter::All => true,
            HistoryScopeFilter::Channel(id) => self.target_mode == 2 && self.target_id == *id,
            HistoryScopeFilter::Server => self.target_mode == 3,
            HistoryScopeFilter::Direct(peer_uid) => {
                self.target_mode == 1
                    && (self.peer_uid == *peer_uid
                        || (self.peer_uid.is_empty()
                            && !self.from_self
                            && self.from_uid == *peer_uid))
            }
        }
    }

    fn into_view(self, history_cursor: u64) -> TextMessageView {
        TextMessageView {
            seq: 0,
            history_cursor,
            from: self.from,
            from_uid: self.from_uid,
            from_id: self.from_id,
            message: self.message,
            target_mode: self.target_mode,
            target_id: self.target_id,
            peer_uid: self.peer_uid,
            from_self: self.from_self,
            at: self.at,
        }
    }
}

async fn list_shard_files(dir: &Path) -> Result<Vec<(u64, PathBuf)>, String> {
    let mut reader = match tokio::fs::read_dir(dir).await {
        Ok(reader) => reader,
        Err(err) if err.kind() == std::io::ErrorKind::NotFound => return Ok(Vec::new()),
        Err(err) => return Err(err.to_string()),
    };
    let mut shards = Vec::new();
    while let Some(entry) = reader.next_entry().await.map_err(|err| err.to_string())? {
        let name = entry.file_name();
        let Some(name_str) = name.to_str() else {
            continue;
        };
        if let Some(shard_id) = parse_shard_id(name_str) {
            shards.push((shard_id, entry.path()));
        }
    }
    shards.sort_unstable_by_key(|(id, _)| *id);
    Ok(shards)
}

async fn write_server_shards(
    dir: &Path,
    entries: &[HistoryEntry],
    shard_size: usize,
    max_shards: usize,
    start_shard_id: u64,
) -> Result<(), String> {
    if entries.is_empty() || shard_size == 0 || max_shards == 0 {
        return Ok(());
    }
    tokio::fs::create_dir_all(dir)
        .await
        .map_err(|err| err.to_string())?;
    let max_entries = shard_size.saturating_mul(max_shards);
    let trimmed = if entries.len() > max_entries {
        &entries[entries.len() - max_entries..]
    } else {
        entries
    };
    for (chunk_idx, chunk) in trimmed.chunks(shard_size).enumerate() {
        let shard_id = start_shard_id.saturating_add(chunk_idx as u64);
        let mut buf = String::new();
        for entry in chunk {
            let line = serde_json::to_string(entry).map_err(|err| err.to_string())?;
            buf.push_str(&line);
            buf.push('\n');
        }
        write_atomic(&shard_file_path(dir, shard_id), buf.as_bytes()).await?;
    }
    Ok(())
}

/// 将旧版单文件 `messages.jsonl` 一次性迁移为按服务器哈希分片的 `history/<hash>/seg-XXXXXX.jsonl`。
pub async fn migrate_legacy_history(
    path: &Path,
    shard_size: usize,
    max_shards_per_server: usize,
) -> Result<(), String> {
    let legacy = history_path(path);
    let raw = match tokio::fs::read_to_string(&legacy).await {
        Ok(raw) => raw,
        Err(err) if err.kind() == std::io::ErrorKind::NotFound => return Ok(()),
        Err(err) => return Err(err.to_string()),
    };

    let root = history_dir(path);
    let mut by_server: HashMap<String, Vec<HistoryEntry>> = HashMap::new();
    let mut malformed = 0usize;
    let mut total = 0usize;
    for line in raw.lines() {
        if line.trim().is_empty() {
            continue;
        }
        total += 1;
        match serde_json::from_str::<HistoryEntry>(line) {
            Ok(entry) => {
                by_server
                    .entry(entry.server_id.clone())
                    .or_default()
                    .push(entry);
            }
            Err(_) => malformed += 1,
        }
    }

    let server_count = by_server.len();
    for (server_id, mut entries) in by_server {
        entries.sort_by_key(|entry| entry.at);
        let dir = server_history_dir(&root, &server_id);
        let existing = list_shard_files(&dir).await?;
        let start_shard_id = existing.last().map_or(1, |(id, _)| id.saturating_add(1));
        write_server_shards(
            &dir,
            &entries,
            shard_size,
            max_shards_per_server,
            start_shard_id,
        )
        .await?;
        prune_excess_shards(&dir, max_shards_per_server).await?;
    }

    match tokio::fs::remove_file(&legacy).await {
        Ok(()) => {}
        Err(err) if err.kind() == std::io::ErrorKind::NotFound => {}
        Err(err) => return Err(err.to_string()),
    }
    if malformed > 0 {
        tracing::warn!(
            target: "session",
            corrupt = malformed,
            "dropped corrupt legacy message history lines during shard migration"
        );
    }
    tracing::info!(
        target: "session",
        total,
        servers = server_count,
        corrupt = malformed,
        "migrated legacy message history to shards"
    );
    Ok(())
}

async fn prune_excess_shards(dir: &Path, max_shards: usize) -> Result<(), String> {
    let shards = list_shard_files(dir).await?;
    if shards.len() <= max_shards {
        return Ok(());
    }
    let remove_count = shards.len() - max_shards;
    for (_, shard_path) in &shards[..remove_count] {
        match tokio::fs::remove_file(shard_path).await {
            Ok(()) => {}
            Err(err) if err.kind() == std::io::ErrorKind::NotFound => {}
            Err(err) => return Err(err.to_string()),
        }
    }
    Ok(())
}

pub async fn append_history(
    path: &Path,
    server_id: &str,
    message: &TextMessageView,
) -> Result<u64, String> {
    migrate_legacy_history(path, HISTORY_SHARD_SIZE, HISTORY_MAX_SHARDS_PER_SERVER).await?;
    let dir = server_history_dir(&history_dir(path), server_id);
    tokio::fs::create_dir_all(&dir)
        .await
        .map_err(|err| err.to_string())?;

    let shards = list_shard_files(&dir).await?;
    let (shard_id, line_index) = match shards.last() {
        Some((latest_id, latest_path)) => {
            let existing = tokio::fs::read_to_string(latest_path)
                .await
                .map_err(|err| err.to_string())?;
            let count = existing.lines().count();
            if count >= HISTORY_SHARD_SIZE {
                (latest_id.saturating_add(1), 0usize)
            } else {
                (*latest_id, count)
            }
        }
        None => (1u64, 0usize),
    };

    let target_path = shard_file_path(&dir, shard_id);
    let line = serde_json::to_string(&HistoryEntry::new(server_id, message))
        .map_err(|err| err.to_string())?;
    let mut file = tokio::fs::OpenOptions::new()
        .create(true)
        .append(true)
        .open(&target_path)
        .await
        .map_err(|err| err.to_string())?;
    file.write_all(format!("{line}\n").as_bytes())
        .await
        .map_err(|err| err.to_string())?;
    file.flush().await.map_err(|err| err.to_string())?;

    prune_excess_shards(&dir, HISTORY_MAX_SHARDS_PER_SERVER).await?;
    Ok(encode_history_cursor(shard_id, line_index))
}

pub async fn load_history_page(
    path: &Path,
    server_id: &str,
    filter: HistoryScopeFilter,
    before_cursor: Option<u64>,
    limit: usize,
) -> Result<HistoryPage, String> {
    migrate_legacy_history(path, HISTORY_SHARD_SIZE, HISTORY_MAX_SHARDS_PER_SERVER).await?;
    if limit == 0 {
        return Ok(HistoryPage {
            messages: Vec::new(),
            has_more: false,
            oldest_cursor: None,
        });
    }

    let dir = server_history_dir(&history_dir(path), server_id);
    let mut shards = list_shard_files(&dir).await?;
    shards.reverse();
    let before = before_cursor.filter(|&c| c > 0).map(decode_history_cursor);

    let mut collected = Vec::with_capacity(limit + 1);
    'outer: for (shard_id, shard_path) in shards {
        if let Some((before_shard, _)) = before
            && shard_id > before_shard
        {
            continue;
        }
        let raw = match tokio::fs::read_to_string(&shard_path).await {
            Ok(raw) => raw,
            Err(err) if err.kind() == std::io::ErrorKind::NotFound => continue,
            Err(err) => return Err(err.to_string()),
        };
        let lines: Vec<&str> = raw.lines().collect();
        for (line_idx, line) in lines.iter().enumerate().rev() {
            if let Some((before_shard, before_line)) = before
                && shard_id == before_shard
                && line_idx >= before_line
            {
                continue;
            }
            if line.trim().is_empty() {
                continue;
            }
            let Ok(entry) = serde_json::from_str::<HistoryEntry>(line) else {
                continue;
            };
            if entry.server_id != server_id || !entry.matches_filter(&filter) {
                continue;
            }
            let cursor = encode_history_cursor(shard_id, line_idx);
            collected.push(entry.into_view(cursor));
            if collected.len() > limit {
                break 'outer;
            }
        }
    }

    let has_more = collected.len() > limit;
    if has_more {
        collected.truncate(limit);
    }
    collected.reverse();
    let oldest_cursor = collected
        .first()
        .map(|msg| msg.history_cursor)
        .filter(|&cursor| cursor > 0);
    Ok(HistoryPage {
        messages: collected,
        has_more,
        oldest_cursor,
    })
}

#[cfg(test)]
pub async fn load_history(
    path: &Path,
    server_id: &str,
    limit: usize,
) -> Result<Vec<TextMessageView>, String> {
    Ok(
        load_history_page(path, server_id, HistoryScopeFilter::All, None, limit)
            .await?
            .messages,
    )
}

/// 启动时按服务器收敛历史分片：先迁移旧版 `messages.jsonl`，再裁剪超额分片或按条数上限压缩。
pub async fn compact_history(path: &Path, limit_per_server: usize) -> Result<(), String> {
    migrate_legacy_history(path, HISTORY_SHARD_SIZE, HISTORY_MAX_SHARDS_PER_SERVER).await?;
    let root = history_dir(path);
    let mut reader = match tokio::fs::read_dir(&root).await {
        Ok(reader) => reader,
        Err(err) if err.kind() == std::io::ErrorKind::NotFound => return Ok(()),
        Err(err) => return Err(err.to_string()),
    };

    let default_capacity = HISTORY_SHARD_SIZE.saturating_mul(HISTORY_MAX_SHARDS_PER_SERVER);
    while let Some(entry) = reader.next_entry().await.map_err(|err| err.to_string())? {
        let dir = entry.path();
        if !entry
            .file_type()
            .await
            .map_err(|err| err.to_string())?
            .is_dir()
        {
            continue;
        }
        if limit_per_server >= default_capacity {
            prune_excess_shards(&dir, HISTORY_MAX_SHARDS_PER_SERVER).await?;
            continue;
        }
        let shards = list_shard_files(&dir).await?;
        let mut kept: VecDeque<HistoryEntry> = VecDeque::new();
        let mut total = 0usize;
        let mut malformed = 0usize;
        for (_, shard_path) in &shards {
            let Ok(raw) = tokio::fs::read_to_string(shard_path).await else {
                continue;
            };
            for line in raw.lines() {
                if line.trim().is_empty() {
                    continue;
                }
                total += 1;
                match serde_json::from_str::<HistoryEntry>(line) {
                    Ok(item) => {
                        if kept.len() >= limit_per_server {
                            kept.pop_front();
                        }
                        kept.push_back(item);
                    }
                    Err(_) => malformed += 1,
                }
            }
        }
        if kept.len() == total && malformed == 0 && shards.len() <= HISTORY_MAX_SHARDS_PER_SERVER {
            continue;
        }
        let entries: Vec<HistoryEntry> = kept.into_iter().collect();
        for (_, shard_path) in &shards {
            let _ = tokio::fs::remove_file(shard_path).await;
        }
        write_server_shards(
            &dir,
            &entries,
            HISTORY_SHARD_SIZE,
            HISTORY_MAX_SHARDS_PER_SERVER,
            1,
        )
        .await?;
        tracing::info!(
            target: "session",
            total,
            kept = entries.len(),
            corrupt = malformed,
            limit_per_server,
            "message history shards compacted"
        );
    }
    Ok(())
}

/// 删除全部本地分片历史与旧版 `messages.jsonl`。
pub async fn clear_history(path: &Path) -> Result<(), String> {
    let dir = history_dir(path);
    match tokio::fs::remove_dir_all(&dir).await {
        Ok(()) => {}
        Err(err) if err.kind() == std::io::ErrorKind::NotFound => {}
        Err(err) => return Err(err.to_string()),
    }
    let legacy = history_path(path);
    match tokio::fs::remove_file(&legacy).await {
        Ok(()) => {}
        Err(err) if err.kind() == std::io::ErrorKind::NotFound => {}
        Err(err) => return Err(err.to_string()),
    }
    Ok(())
}

pub async fn load_identity(path: &Path) -> Result<Identity, String> {
    match tokio::fs::read_to_string(path).await {
        Ok(raw) => identityFromString(raw.trim()).map_err(|error| error.to_string()),
        Err(error) if error.kind() == std::io::ErrorKind::NotFound => {
            let identity = generateIdentity(IDENTITY_SECURITY_LEVEL);
            if let Err(err) = save_identity_atomic(path, &identity).await {
                tracing::warn!(
                    target: "session",
                    error = %err,
                    "failed to persist newly generated identity"
                );
                return Err(err);
            }
            tracing::info!(
                target: "session",
                level = IDENTITY_SECURITY_LEVEL,
                "generated new identity"
            );
            Ok(identity)
        }
        Err(error) => Err(error.to_string()),
    }
}

/// 原子写身份文件：临时文件 + fsync + rename。
///
/// 身份文件承载用户在服务器上的全部权限，挖矿中途被杀也不能留下半个文件。
pub async fn save_identity_atomic(path: &Path, identity: &Identity) -> Result<(), String> {
    write_atomic(path, identity.to_string().as_bytes()).await
}

async fn write_atomic(path: &Path, bytes: &[u8]) -> Result<(), String> {
    crate::atomic_fs::write_atomic_async(
        path.to_path_buf(),
        bytes.to_vec(),
        crate::atomic_fs::AtomicWriteOptions::SENSITIVE,
    )
    .await
    .map_err(|error| error.to_string())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[tokio::test]
    async fn invalid_identity_is_not_replaced_with_a_new_key() {
        let dir = std::env::temp_dir().join(format!(
            "flspeak-invalid-identity-{:x}",
            rand::random::<u64>()
        ));
        tokio::fs::create_dir_all(&dir).await.unwrap();
        let path = dir.join("identity.json");
        tokio::fs::write(&path, b"invalid identity - preserve for recovery")
            .await
            .unwrap();
        assert!(load_identity(&path).await.is_err());
        assert_eq!(
            tokio::fs::read(&path).await.unwrap(),
            b"invalid identity - preserve for recovery"
        );
        tokio::fs::remove_dir_all(&dir).await.unwrap();
    }

    #[tokio::test]
    async fn atomic_replacement_failure_preserves_destination_and_cleans_staging() {
        let dir = std::env::temp_dir().join(format!(
            "flspeak-atomic-failure-{:x}",
            rand::random::<u64>()
        ));
        let path = dir.join("identity.json");
        tokio::fs::create_dir_all(&path).await.unwrap();
        tokio::fs::write(path.join("keep"), b"original")
            .await
            .unwrap();
        assert!(write_atomic(&path, b"replacement").await.is_err());
        assert_eq!(
            tokio::fs::read(path.join("keep")).await.unwrap(),
            b"original"
        );
        let mut entries = tokio::fs::read_dir(&dir).await.unwrap();
        assert_eq!(
            entries.next_entry().await.unwrap().unwrap().file_name(),
            "identity.json"
        );
        assert!(entries.next_entry().await.unwrap().is_none());
        tokio::fs::remove_dir_all(&dir).await.unwrap();
    }

    #[tokio::test]
    async fn concurrent_atomic_writes_publish_only_complete_files() {
        let dir = std::env::temp_dir().join(format!(
            "flspeak-atomic-concurrent-{:x}",
            rand::random::<u64>()
        ));
        let path = dir.join("data.json");
        let mut writes = Vec::new();
        for index in 0..12u8 {
            let path = path.clone();
            writes.push(tokio::spawn(async move {
                write_atomic(&path, &vec![index; 32 * 1024]).await
            }));
        }
        for write in writes {
            write.await.unwrap().unwrap();
        }
        let bytes = tokio::fs::read(&path).await.unwrap();
        assert_eq!(bytes.len(), 32 * 1024);
        assert!(bytes.iter().all(|byte| *byte == bytes[0]));
        let mut entries = tokio::fs::read_dir(&dir).await.unwrap();
        assert!(entries.next_entry().await.unwrap().is_some());
        assert!(entries.next_entry().await.unwrap().is_none());
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            assert_eq!(
                tokio::fs::metadata(&path)
                    .await
                    .unwrap()
                    .permissions()
                    .mode()
                    & 0o777,
                0o600
            );
        }
        tokio::fs::remove_dir_all(&dir).await.unwrap();
    }

    #[tokio::test]
    async fn identity_is_generated_once_and_reloaded() {
        let dir = std::env::temp_dir().join("flspeak-session-identity-test");
        let path = identity_path(&dir.join("preferences.json"));
        let _ = tokio::fs::remove_dir_all(&dir).await;

        let first = load_identity(&path).await.unwrap();
        let second = load_identity(&path).await.unwrap();
        assert_eq!(first.to_string(), second.to_string());
        assert_eq!(first.public_key_base64(), second.public_key_base64());

        let _ = tokio::fs::remove_dir_all(&dir).await;
    }

    fn message(at: u64, text: &str) -> TextMessageView {
        TextMessageView {
            seq: 0,
            history_cursor: 0,
            from: "alice".into(),
            from_uid: "uid-alice".into(),
            from_id: 8,
            message: text.into(),
            target_mode: 2,
            target_id: 7,
            peer_uid: String::new(),
            from_self: false,
            at,
        }
    }

    #[tokio::test]
    async fn identity_write_is_atomic_and_leaves_no_temp_file() {
        let dir = std::env::temp_dir().join("flspeak-session-atomic-identity-test");
        let path = identity_path(&dir.join("preferences.json"));
        let _ = tokio::fs::remove_dir_all(&dir).await;

        let identity = load_identity(&path).await.unwrap();
        save_identity_atomic(&path, &identity).await.unwrap();

        let raw = tokio::fs::read_to_string(&path).await.unwrap();
        assert_eq!(raw, identity.to_string());
        assert!(
            !tokio::fs::try_exists(path.with_file_name("identity.json.tmp"))
                .await
                .unwrap()
        );

        let _ = tokio::fs::remove_dir_all(&dir).await;
    }

    #[tokio::test]
    async fn history_appends_and_loads_the_latest_messages() {
        let dir = std::env::temp_dir().join("flspeak-session-history-test");
        let path = history_path(&dir.join("preferences.json"));
        let _ = tokio::fs::remove_dir_all(&dir).await;

        for index in 0..5 {
            append_history(&path, "ts.example.com:9987", &message(index, "hi"))
                .await
                .unwrap();
        }
        append_history(&path, "other.example.com:9987", &message(6, "other"))
            .await
            .unwrap();

        let loaded = load_history(&path, "ts.example.com:9987", 3).await.unwrap();
        assert_eq!(loaded.len(), 3);
        assert_eq!(loaded[0].at, 2);
        assert_eq!(loaded[0].from_id, 8);
        assert_eq!(loaded[2].at, 4);

        append_history(
            &path,
            "ts.example.com:9987",
            &TextMessageView {
                target_mode: 1,
                target_id: 8,
                peer_uid: "uid-alice".into(),
                ..message(7, "dm")
            },
        )
        .await
        .unwrap();
        let loaded = load_history(&path, "ts.example.com:9987", 1).await.unwrap();
        assert_eq!(loaded[0].peer_uid, "uid-alice");
        assert_eq!(loaded[0].target_mode, 1);

        let _ = tokio::fs::remove_dir_all(&dir).await;
    }

    #[tokio::test]
    async fn history_without_peer_uid_still_loads() {
        let dir = std::env::temp_dir().join("flspeak-session-legacy-history-test");
        let path = history_path(&dir.join("preferences.json"));
        let _ = tokio::fs::remove_dir_all(&dir).await;
        tokio::fs::create_dir_all(&dir).await.unwrap();
        tokio::fs::write(
            &path,
            concat!(
                "{\"server_id\":\"ts.example.com:9987\",\"at\":1,\"from\":\"alice\",",
                "\"from_uid\":\"uid-alice\",\"from_id\":8,\"message\":\"hi\",",
                "\"target_mode\":1,\"target_id\":7}\n"
            ),
        )
        .await
        .unwrap();

        let loaded = load_history(&path, "ts.example.com:9987", 5).await.unwrap();
        assert_eq!(loaded.len(), 1);
        assert_eq!(loaded[0].peer_uid, "");

        let _ = tokio::fs::remove_dir_all(&dir).await;
    }

    #[tokio::test]
    async fn history_compaction_keeps_a_limit_per_server() {
        let dir = std::env::temp_dir().join("flspeak-session-compact-test");
        let path = history_path(&dir.join("preferences.json"));
        let _ = tokio::fs::remove_dir_all(&dir).await;

        for index in 0..10 {
            append_history(&path, "a.example.com:9987", &message(index, "a"))
                .await
                .unwrap();
            append_history(&path, "b.example.com:9987", &message(index, "b"))
                .await
                .unwrap();
        }
        compact_history(&path, 3).await.unwrap();

        assert_eq!(
            load_history(&path, "a.example.com:9987", 10)
                .await
                .unwrap()
                .len(),
            3
        );
        assert_eq!(
            load_history(&path, "b.example.com:9987", 10)
                .await
                .unwrap()
                .len(),
            3
        );

        let _ = tokio::fs::remove_dir_all(&dir).await;
    }

    #[tokio::test]
    async fn malformed_history_lines_are_skipped() {
        let dir = std::env::temp_dir().join("flspeak-session-bad-history-test");
        let path = history_path(&dir.join("preferences.json"));
        let _ = tokio::fs::remove_dir_all(&dir).await;
        tokio::fs::create_dir_all(&dir).await.unwrap();
        tokio::fs::write(&path, "not json\n{\"server_id\":\"x\"}\n")
            .await
            .unwrap();

        assert!(
            load_history(&path, "x", 10).await.unwrap().is_empty(),
            "a bad line must not break history loading"
        );
        compact_history(&path, 10).await.unwrap();
        assert!(!tokio::fs::try_exists(&path).await.unwrap());
        assert!(load_history(&path, "x", 10).await.unwrap().is_empty());

        let _ = tokio::fs::remove_dir_all(&dir).await;
    }

    #[tokio::test]
    async fn sharded_history_rotates_shards_bounds_retention_and_pages_by_scope() {
        let dir = std::env::temp_dir().join(format!(
            "flspeak-sharded-history-{:x}",
            rand::random::<u64>()
        ));
        let path = history_path(&dir.join("preferences.json"));
        let _ = tokio::fs::remove_dir_all(&dir).await;

        let total = HISTORY_SHARD_SIZE + 25;
        let mut cursors = Vec::new();
        for idx in 0..total {
            let msg = TextMessageView {
                target_mode: if idx % 3 == 0 { 3 } else { 2 },
                target_id: if idx % 3 == 0 {
                    0
                } else if idx % 2 == 0 {
                    10
                } else {
                    20
                },
                ..message(1000, &format!("m-{idx}"))
            };
            let cursor = append_history(&path, "srv-a:9987", &msg).await.unwrap();
            assert!(cursor > 0);
            cursors.push(cursor);
        }
        // Cursors must be strictly increasing even when timestamps are identical.
        for pair in cursors.windows(2) {
            assert!(pair[0] < pair[1], "expected monotonic cursor: {pair:?}");
        }

        // First page of channel 10 returns newest 5 items and indicates has_more.
        let page1 = load_history_page(
            &path,
            "srv-a:9987",
            HistoryScopeFilter::Channel(10),
            None,
            5,
        )
        .await
        .unwrap();
        assert_eq!(page1.messages.len(), 5);
        assert!(page1.has_more);
        assert_eq!(page1.oldest_cursor, Some(page1.messages[0].history_cursor));

        // Second page starts strictly before page1.oldest_cursor with zero overlap.
        let page2 = load_history_page(
            &path,
            "srv-a:9987",
            HistoryScopeFilter::Channel(10),
            page1.oldest_cursor,
            5,
        )
        .await
        .unwrap();
        assert_eq!(page2.messages.len(), 5);
        assert!(
            page2.messages.last().unwrap().history_cursor
                < page1.messages.first().unwrap().history_cursor
        );

        // Legacy DM without peer_uid still matches Direct(from_uid) when !from_self.
        let legacy_dm = TextMessageView {
            from_uid: "alice-uid".into(),
            target_mode: 1,
            target_id: 1,
            peer_uid: String::new(),
            from_self: false,
            ..message(2000, "legacy dm")
        };
        append_history(&path, "srv-a:9987", &legacy_dm)
            .await
            .unwrap();
        let dm_page = load_history_page(
            &path,
            "srv-a:9987",
            HistoryScopeFilter::Direct("alice-uid".into()),
            None,
            10,
        )
        .await
        .unwrap();
        assert_eq!(dm_page.messages.len(), 1);
        assert_eq!(dm_page.messages[0].message, "legacy dm");
        assert!(!dm_page.has_more);

        // Clear removes all shards.
        clear_history(&path).await.unwrap();
        let after_clear = load_history_page(&path, "srv-a:9987", HistoryScopeFilter::All, None, 10)
            .await
            .unwrap();
        assert!(after_clear.messages.is_empty());
        assert!(!after_clear.has_more);
        assert!(after_clear.oldest_cursor.is_none());

        let _ = tokio::fs::remove_dir_all(&dir).await;
    }

    #[tokio::test]
    async fn legacy_messages_jsonl_migrates_into_shards_and_skips_corrupt_lines() {
        let dir = std::env::temp_dir().join(format!(
            "flspeak-migrate-history-{:x}",
            rand::random::<u64>()
        ));
        let path = history_path(&dir.join("preferences.json"));
        let _ = tokio::fs::remove_dir_all(&dir).await;
        tokio::fs::create_dir_all(&dir).await.unwrap();
        let mut legacy = String::new();
        for idx in 0..4 {
            let line = serde_json::to_string(&HistoryEntry::new(
                "srv-m:9987",
                &message(10 + idx, &format!("old-{idx}")),
            ))
            .unwrap();
            legacy.push_str(&line);
            legacy.push('\n');
        }
        legacy.push_str("corrupt-line\n");
        tokio::fs::write(&path, legacy).await.unwrap();

        let page = load_history_page(&path, "srv-m:9987", HistoryScopeFilter::All, None, 10)
            .await
            .unwrap();
        assert_eq!(page.messages.len(), 4);
        assert_eq!(page.messages[0].message, "old-0");
        assert_eq!(page.messages[3].message, "old-3");
        assert!(!tokio::fs::try_exists(&path).await.unwrap());
        assert!(tokio::fs::try_exists(history_dir(&path)).await.unwrap());

        let _ = tokio::fs::remove_dir_all(&dir).await;
    }
}
