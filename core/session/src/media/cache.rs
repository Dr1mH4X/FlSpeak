//! 媒体磁盘缓存原语：OS 缓存目录路由、通用 FIFO 磁盘队列、原子替换与 LRU 淘汰。

use std::collections::HashSet;
use std::path::{Path, PathBuf};
use std::sync::Once;
use std::time::{Duration, SystemTime};

use parking_lot::RwLock;
use sha1::{Digest, Sha1};
use tokio::sync::mpsc;

#[derive(Debug, Clone)]
struct ConfiguredCacheRoot {
    data_dir: PathBuf,
    cache_dir: PathBuf,
}

static CONFIGURED_CACHE_ROOT: RwLock<Option<ConfiguredCacheRoot>> = RwLock::new(None);
static LEGACY_CLEANUP_ONCE: Once = Once::new();

const LEGACY_CACHE_DIR_NAMES: [&str; 3] = ["avatars", "channel-icons", "channel-images"];

fn paths_match(a: &Path, b: &Path) -> bool {
    if a == b {
        return true;
    }
    match (std::fs::canonicalize(a), std::fs::canonicalize(b)) {
        (Ok(ca), Ok(cb)) => ca == cb,
        _ => false,
    }
}

/// 在启动阶段登记数据目录与可重建 OS 媒体缓存目录的映射关系。
///
/// 若 `cache_dir` 与 `data_dir` 不同，则在后台一次性尽力清理旧版落在 `data_dir` 下的可重建缓存子目录。
pub fn configure_cache_root(data_dir: PathBuf, cache_dir: PathBuf) {
    if data_dir.as_os_str().is_empty() || cache_dir.as_os_str().is_empty() {
        return;
    }
    if let Some(existing) = CONFIGURED_CACHE_ROOT.read().as_ref()
        && existing.data_dir == data_dir
        && existing.cache_dir == cache_dir
    {
        return;
    }
    let should_cleanup = !paths_match(&data_dir, &cache_dir);
    let mut guard = CONFIGURED_CACHE_ROOT.write();
    *guard = Some(ConfiguredCacheRoot {
        data_dir: data_dir.clone(),
        cache_dir: cache_dir.clone(),
    });
    drop(guard);

    if should_cleanup {
        LEGACY_CLEANUP_ONCE.call_once(move || {
            let _ = std::thread::Builder::new()
                .name("flspeak-legacy-cache-clean".into())
                .spawn(move || {
                    for name in LEGACY_CACHE_DIR_NAMES {
                        let legacy = data_dir.join(name);
                        let target = cache_dir.join(name);
                        if !legacy.exists() || paths_match(&legacy, &target) {
                            continue;
                        }
                        if let Err(error) = std::fs::remove_dir_all(&legacy)
                            && error.kind() != std::io::ErrorKind::NotFound
                        {
                            tracing::warn!(
                                target: "session",
                                cache = name,
                                error = %error,
                                "failed to clean legacy media cache directory"
                            );
                        }
                    }
                });
        });
    }
}

fn resolve_cache_base_with(
    configured: Option<&ConfiguredCacheRoot>,
    store_path: &Path,
) -> Option<PathBuf> {
    if !has_store_path(store_path) {
        return None;
    }
    let parent = store_path.parent().filter(|p| !p.as_os_str().is_empty())?;
    if let Some(cfg) = configured
        && paths_match(parent, &cfg.data_dir)
    {
        return Some(cfg.cache_dir.clone());
    }
    Some(parent.to_path_buf())
}

/// 解析给定 `store_path` 对应的可重建媒体缓存根目录；隔离单测路径自动回退至同级目录。
pub(super) fn resolve_cache_base(store_path: &Path) -> Option<PathBuf> {
    let guard = CONFIGURED_CACHE_ROOT.read();
    resolve_cache_base_with(guard.as_ref(), store_path)
}

/// 解析全局可重建媒体缓存根目录（供跨服共享的 `remote-images/` 使用）。
pub(super) fn global_cache_root() -> Option<PathBuf> {
    let configured = CONFIGURED_CACHE_ROOT
        .read()
        .as_ref()
        .map(|cfg| cfg.cache_dir.clone());
    configured.or_else(|| crate::settings::SettingsManager::data_dir().ok())
}

/// 单线程 FIFO 后台磁盘任务契约。
pub(crate) trait DiskJob: Send + 'static {
    fn run(self);
}

enum QueueMsg<J> {
    Job(J),
    #[cfg(test)]
    Flush(tokio::sync::oneshot::Sender<()>),
}

/// 具名 FIFO 磁盘工作线程队列：保证同域读写/删除严格有序，启动或投递失败时回退内联执行。
pub(crate) struct DiskQueue<J: DiskJob> {
    tx: Option<mpsc::UnboundedSender<QueueMsg<J>>>,
}

impl<J: DiskJob> DiskQueue<J> {
    pub(crate) fn new(thread_name: &'static str) -> Self {
        let (tx, mut rx) = mpsc::unbounded_channel::<QueueMsg<J>>();
        match std::thread::Builder::new()
            .name(thread_name.into())
            .spawn(move || {
                while let Some(msg) = rx.blocking_recv() {
                    match msg {
                        QueueMsg::Job(job) => job.run(),
                        #[cfg(test)]
                        QueueMsg::Flush(reply) => {
                            let _ = reply.send(());
                        }
                    }
                }
            }) {
            Ok(_) => Self { tx: Some(tx) },
            Err(error) => {
                tracing::warn!(
                    target: "session",
                    worker = thread_name,
                    error = %error,
                    "failed to spawn disk worker thread; falling back to inline IO"
                );
                Self { tx: None }
            }
        }
    }

    pub(crate) fn dispatch(&self, job: J) {
        if let Some(tx) = &self.tx {
            if let Err(mpsc::error::SendError(QueueMsg::Job(job))) = tx.send(QueueMsg::Job(job)) {
                job.run();
            }
        } else {
            job.run();
        }
    }

    #[cfg(test)]
    pub(crate) async fn flush(&self) {
        let Some(tx) = &self.tx else {
            return;
        };
        let (reply, rx) = tokio::sync::oneshot::channel();
        if tx.send(QueueMsg::Flush(reply)).is_ok() {
            let _ = rx.await;
        }
    }
}

#[derive(Debug, Clone, Copy)]
pub(super) struct MediaCacheSpec {
    pub(super) dir_name: &'static str,
    pub(super) max_entry_bytes: usize,
    pub(super) max_files_per_server: usize,
    pub(super) max_bytes_per_server: u64,
    pub(super) sync_all: bool,
}

#[derive(Debug, Clone, Copy)]
pub(super) struct FlatCacheSpec {
    pub(super) dir_name: &'static str,
    pub(super) max_entry_bytes: usize,
    pub(super) max_files: usize,
    pub(super) max_bytes: u64,
    pub(super) sync_all: bool,
}

fn has_store_path(store_path: &Path) -> bool {
    !store_path.as_os_str().is_empty()
}

fn is_valid_file_name(file_name: &str) -> bool {
    !file_name.is_empty()
        && file_name != "."
        && file_name != ".."
        && !file_name.contains(['/', '\\', '\0'])
}

pub(super) fn sha1_hex(input: &str) -> String {
    let digest = Sha1::digest(input.as_bytes());
    let mut hex = String::with_capacity(digest.len() * 2);
    for byte in digest {
        use std::fmt::Write;
        let _ = write!(&mut hex, "{byte:02x}");
    }
    hex
}

pub(super) fn sha256_hex(input: &str) -> String {
    let digest = ring::digest::digest(&ring::digest::SHA256, input.as_bytes());
    let mut hex = String::with_capacity(digest.as_ref().len() * 2);
    for byte in digest.as_ref() {
        use std::fmt::Write;
        let _ = write!(&mut hex, "{byte:02x}");
    }
    hex
}

fn cache_root(store_path: &Path, spec: MediaCacheSpec) -> PathBuf {
    match resolve_cache_base(store_path) {
        Some(base) => base.join(spec.dir_name),
        None => store_path.with_file_name(spec.dir_name),
    }
}

pub(super) fn server_dir(store_path: &Path, spec: MediaCacheSpec, server_id: &str) -> PathBuf {
    cache_root(store_path, spec).join(sha1_hex(server_id))
}

pub(super) fn flat_dir(cache_base: &Path, spec: FlatCacheSpec) -> PathBuf {
    cache_base.join(spec.dir_name)
}

pub(super) fn load_hit_in_dir(
    dir: &Path,
    file_name: &str,
    max_entry_bytes: usize,
    mtime_touch_interval: Duration,
) -> Option<Vec<u8>> {
    if !is_valid_file_name(file_name) {
        return None;
    }
    let path = dir.join(file_name);
    match std::fs::read(&path) {
        Ok(bytes) if !bytes.is_empty() && bytes.len() <= max_entry_bytes => {
            let should_touch = if mtime_touch_interval.is_zero() {
                true
            } else {
                let now = SystemTime::now();
                std::fs::metadata(&path)
                    .and_then(|meta| meta.modified())
                    .ok()
                    .and_then(|modified| now.duration_since(modified).ok())
                    .is_none_or(|age| age >= mtime_touch_interval)
            };
            if should_touch && let Ok(file) = std::fs::OpenOptions::new().write(true).open(&path) {
                let _ = file.set_modified(SystemTime::now());
            }
            Some(bytes)
        }
        Ok(_) => {
            let _ = std::fs::remove_file(&path);
            None
        }
        Err(_) => None,
    }
}

pub(super) fn remove_file_in_dir(dir: &Path, file_name: &str) {
    if !is_valid_file_name(file_name) {
        return;
    }
    let _ = std::fs::remove_file(dir.join(file_name));
}

pub(super) fn load_hit(
    store_path: &Path,
    spec: MediaCacheSpec,
    server_id: &str,
    file_name: &str,
) -> Option<Vec<u8>> {
    if !has_store_path(store_path) {
        return None;
    }
    load_hit_in_dir(
        &server_dir(store_path, spec, server_id),
        file_name,
        spec.max_entry_bytes,
        Duration::ZERO,
    )
}

pub(super) fn load_flat_hit(
    cache_base: &Path,
    spec: FlatCacheSpec,
    file_name: &str,
    mtime_touch_interval: Duration,
) -> Option<Vec<u8>> {
    load_hit_in_dir(
        &flat_dir(cache_base, spec),
        file_name,
        spec.max_entry_bytes,
        mtime_touch_interval,
    )
}

/// 写入临时文件后原子替换目标；`label` 只用于错误与日志文案。
pub(super) fn write_atomic(
    path: &Path,
    bytes: &[u8],
    sync_all: bool,
    label: &str,
) -> Result<(), String> {
    crate::atomic_fs::write_atomic(
        path,
        bytes,
        crate::atomic_fs::AtomicWriteOptions::cache(sync_all),
    )
    .map_err(|err| format!("failed to persist the {label} cache: {err}"))
}

pub(super) fn save_atomic_in_dir(
    dir: &Path,
    file_name: &str,
    bytes: &[u8],
    max_entry_bytes: usize,
    sync_all: bool,
    label: &str,
) -> Result<(), String> {
    if !is_valid_file_name(file_name) || bytes.is_empty() || bytes.len() > max_entry_bytes {
        return Err(format!("invalid {label} cache data"));
    }
    write_atomic(&dir.join(file_name), bytes, sync_all, label)
}

#[allow(clippy::too_many_arguments)]
pub(super) fn save_in_dir(
    dir: &Path,
    file_name: &str,
    bytes: &[u8],
    max_entry_bytes: usize,
    max_files: usize,
    max_bytes: u64,
    sync_all: bool,
    label: &str,
) -> Result<(), String> {
    save_atomic_in_dir(dir, file_name, bytes, max_entry_bytes, sync_all, label)?;
    evict_over_budget(dir, max_files, max_bytes);
    Ok(())
}

pub(super) fn save_flat(
    cache_base: &Path,
    spec: FlatCacheSpec,
    file_name: &str,
    bytes: &[u8],
) -> Result<(), String> {
    let dir = flat_dir(cache_base, spec);
    save_in_dir(
        &dir,
        file_name,
        bytes,
        spec.max_entry_bytes,
        spec.max_files,
        spec.max_bytes,
        spec.sync_all,
        spec.dir_name,
    )
}

pub(super) fn remove_flat_entry(cache_base: &Path, spec: FlatCacheSpec, file_name: &str) {
    remove_file_in_dir(&flat_dir(cache_base, spec), file_name);
}

fn remove_dir_if_exists(dir: &Path, label: &str) -> Result<(), String> {
    match std::fs::remove_dir_all(dir) {
        Ok(()) => Ok(()),
        Err(err) if err.kind() == std::io::ErrorKind::NotFound => Ok(()),
        Err(err) => Err(format!("failed to clear {label} cache directory: {err}")),
    }
}

/// 清空按服务器组织的指定可重建媒体缓存根目录（不影响兄弟目录与持久数据）。
pub(super) fn clear_all(store_path: &Path, spec: MediaCacheSpec) -> Result<(), String> {
    let Some(base) = resolve_cache_base(store_path) else {
        return Ok(());
    };
    remove_dir_if_exists(&base.join(spec.dir_name), spec.dir_name)
}

/// 清空平铺组织的指定可重建媒体缓存目录（不影响兄弟目录与持久数据）。
pub(super) fn clear_flat_all(cache_base: &Path, spec: FlatCacheSpec) -> Result<(), String> {
    if cache_base.as_os_str().is_empty() {
        return Ok(());
    }
    remove_dir_if_exists(&cache_base.join(spec.dir_name), spec.dir_name)
}

pub(super) fn save_atomic(
    store_path: &Path,
    spec: MediaCacheSpec,
    server_id: &str,
    file_name: &str,
    bytes: &[u8],
) -> Result<PathBuf, String> {
    if !has_store_path(store_path) {
        return Err("cache store path is empty".to_string());
    }
    let dir = server_dir(store_path, spec, server_id);
    save_atomic_in_dir(
        &dir,
        file_name,
        bytes,
        spec.max_entry_bytes,
        spec.sync_all,
        spec.dir_name,
    )?;
    Ok(dir)
}

pub(super) fn save(
    store_path: &Path,
    spec: MediaCacheSpec,
    server_id: &str,
    file_name: &str,
    bytes: &[u8],
) -> Result<(), String> {
    save_with_limits(
        store_path,
        spec,
        server_id,
        file_name,
        bytes,
        spec.max_files_per_server,
        spec.max_bytes_per_server,
    )
}

pub(super) fn save_with_limits(
    store_path: &Path,
    spec: MediaCacheSpec,
    server_id: &str,
    file_name: &str,
    bytes: &[u8],
    max_files: usize,
    max_bytes: u64,
) -> Result<(), String> {
    let dir = save_atomic(store_path, spec, server_id, file_name, bytes)?;
    evict_over_budget(&dir, max_files, max_bytes);
    Ok(())
}

struct CachedEntry {
    path: PathBuf,
    len: u64,
    modified: SystemTime,
}

pub(super) fn evict_over_budget(dir: &Path, max_files: usize, max_bytes: u64) {
    let Ok(read_dir) = std::fs::read_dir(dir) else {
        return;
    };
    let mut entries = Vec::new();
    let mut total_bytes = 0u64;

    for item in read_dir.flatten() {
        let path = item.path();
        if path.extension().and_then(|ext| ext.to_str()) != Some("bin") {
            continue;
        }
        let Ok(meta) = item.metadata() else {
            continue;
        };
        if !meta.is_file() {
            continue;
        }
        let len = meta.len();
        let modified = meta.modified().unwrap_or(SystemTime::UNIX_EPOCH);
        total_bytes = total_bytes.saturating_add(len);
        entries.push(CachedEntry {
            path,
            len,
            modified,
        });
    }

    let mut count = entries.len();
    if count <= max_files && total_bytes <= max_bytes {
        return;
    }
    let initial_count = count;
    let initial_bytes = total_bytes;

    entries.sort_by(|a, b| {
        a.modified
            .cmp(&b.modified)
            .then_with(|| a.path.cmp(&b.path))
    });
    for entry in entries {
        if count <= max_files && total_bytes <= max_bytes {
            break;
        }
        match std::fs::remove_file(&entry.path) {
            Ok(()) => {
                count -= 1;
                total_bytes = total_bytes.saturating_sub(entry.len);
            }
            Err(error) => tracing::warn!(
                target: "session",
                error = %error,
                "failed to evict a media cache file"
            ),
        }
    }
    tracing::debug!(
        target: "session",
        evicted_files = initial_count - count,
        freed_bytes = initial_bytes.saturating_sub(total_bytes),
        remaining_files = count,
        "media cache evicted over budget"
    );
}

pub(super) fn remove_files_matching(
    store_path: &Path,
    spec: MediaCacheSpec,
    server_id: &str,
    predicate: impl Fn(&str) -> bool,
) {
    if !has_store_path(store_path) {
        return;
    }
    let dir = server_dir(store_path, spec, server_id);
    let Ok(read_dir) = std::fs::read_dir(&dir) else {
        return;
    };
    for item in read_dir.flatten() {
        let Ok(meta) = item.metadata() else {
            continue;
        };
        if !meta.is_file() {
            continue;
        }
        let Some(name) = item.file_name().to_str().map(str::to_owned) else {
            continue;
        };
        if predicate(&name) {
            let _ = std::fs::remove_file(item.path());
        }
    }
}

pub(super) fn prune_orphans(store_path: &Path, spec: MediaCacheSpec, active_server_ids: &[&str]) {
    if !has_store_path(store_path) {
        return;
    }
    let root = cache_root(store_path, spec);
    let read_dir = match std::fs::read_dir(&root) {
        Ok(read_dir) => read_dir,
        Err(error) => {
            if error.kind() != std::io::ErrorKind::NotFound {
                tracing::warn!(
                    target: "session",
                    cache = spec.dir_name,
                    error = %error,
                    "failed to scan the media cache for orphans"
                );
            }
            return;
        }
    };
    let valid: HashSet<String> = active_server_ids.iter().map(|id| sha1_hex(id)).collect();
    let mut removed = 0usize;
    for item in read_dir.flatten() {
        let orphan = item
            .file_name()
            .to_str()
            .is_none_or(|name| !valid.contains(name));
        if !orphan {
            continue;
        }
        let path = item.path();
        let outcome = if path.is_dir() {
            std::fs::remove_dir_all(path)
        } else {
            std::fs::remove_file(path)
        };
        match outcome {
            Ok(()) => removed += 1,
            Err(error) => tracing::warn!(
                target: "session",
                cache = spec.dir_name,
                error = %error,
                "failed to remove an orphaned media cache entry"
            ),
        }
    }
    if removed > 0 {
        tracing::debug!(
            target: "session",
            cache = spec.dir_name,
            removed,
            "pruned orphaned media cache entries"
        );
    }
}

pub(super) fn remove_server(store_path: &Path, spec: MediaCacheSpec, server_id: &str) {
    if !has_store_path(store_path) {
        return;
    }
    let dir = server_dir(store_path, spec, server_id);
    if dir.exists()
        && let Err(error) = std::fs::remove_dir_all(dir)
    {
        tracing::warn!(
            target: "session",
            cache = spec.dir_name,
            error = %error,
            "failed to remove a server media cache"
        );
    }
}

pub(super) fn move_server(store_path: &Path, spec: MediaCacheSpec, old_id: &str, new_id: &str) {
    if !has_store_path(store_path) || old_id == new_id {
        return;
    }
    let from = server_dir(store_path, spec, old_id);
    if !from.exists() {
        return;
    }
    let to = server_dir(store_path, spec, new_id);
    if to.exists() {
        let _ = std::fs::remove_dir_all(&to);
    }
    let _ = std::fs::rename(&from, &to);
}

#[cfg(test)]
mod tests {
    use super::*;

    const TEST_SPEC: MediaCacheSpec = MediaCacheSpec {
        dir_name: "test-media",
        max_entry_bytes: 16,
        max_files_per_server: 4,
        max_bytes_per_server: 32,
        sync_all: false,
    };

    const SYNC_SPEC: MediaCacheSpec = MediaCacheSpec {
        sync_all: true,
        ..TEST_SPEC
    };

    const FLAT_SPEC: FlatCacheSpec = FlatCacheSpec {
        dir_name: "test-flat",
        max_entry_bytes: 16,
        max_files: 2,
        max_bytes: 32,
        sync_all: false,
    };

    fn temp_store_path(label: &str) -> (PathBuf, PathBuf) {
        let dir = std::env::temp_dir().join(format!(
            "flspeak-media-cache-{label}-{:x}",
            rand::random::<u64>()
        ));
        let _ = std::fs::create_dir_all(&dir);
        (dir.clone(), dir.join("preferences.json"))
    }

    #[test]
    fn empty_store_path_is_a_safe_noop_and_rejects_save() {
        let empty = PathBuf::new();
        assert_eq!(load_hit(&empty, TEST_SPEC, "srv:9987", "a.bin"), None);
        assert!(save(&empty, TEST_SPEC, "srv:9987", "a.bin", &[1]).is_err());
        prune_orphans(&empty, TEST_SPEC, &["srv:9987"]);
        remove_server(&empty, TEST_SPEC, "srv:9987");
        move_server(&empty, TEST_SPEC, "a", "b");
        remove_files_matching(&empty, TEST_SPEC, "srv:9987", |_| true);
    }

    #[test]
    fn resolves_configured_cache_root_only_for_matching_data_dir() {
        let data_dir =
            std::env::temp_dir().join(format!("flspeak-data-{:x}", rand::random::<u64>()));
        let cache_dir =
            std::env::temp_dir().join(format!("flspeak-cache-{:x}", rand::random::<u64>()));
        let other_dir =
            std::env::temp_dir().join(format!("flspeak-other-{:x}", rand::random::<u64>()));
        std::fs::create_dir_all(&data_dir).unwrap();
        std::fs::create_dir_all(&cache_dir).unwrap();
        std::fs::create_dir_all(&other_dir).unwrap();

        let cfg = ConfiguredCacheRoot {
            data_dir: data_dir.clone(),
            cache_dir: cache_dir.clone(),
        };
        assert_eq!(
            resolve_cache_base_with(Some(&cfg), &data_dir.join("preferences.json")),
            Some(cache_dir.clone())
        );
        assert_eq!(
            resolve_cache_base_with(Some(&cfg), &other_dir.join("preferences.json")),
            Some(other_dir.clone())
        );
        assert_eq!(
            resolve_cache_base_with(None, &data_dir.join("preferences.json")),
            Some(data_dir.clone())
        );

        let _ = std::fs::remove_dir_all(&data_dir);
        let _ = std::fs::remove_dir_all(&cache_dir);
        let _ = std::fs::remove_dir_all(&other_dir);
    }

    #[test]
    fn flat_cache_respects_sha256_keys_mtime_throttle_and_eviction() {
        let (dir, _) = temp_store_path("flat");
        let h1 = sha256_hex("https://example.com/a.png");
        let h2 = sha256_hex("https://example.com/b.png");
        let h3 = sha256_hex("https://example.com/c.png");
        assert_eq!(h1.len(), 64);
        assert_ne!(h1, h2);

        save_flat(&dir, FLAT_SPEC, &format!("{h1}.bin"), &[1, 2, 3]).unwrap();
        let entry1 = flat_dir(&dir, FLAT_SPEC).join(format!("{h1}.bin"));
        let recent = SystemTime::now() - Duration::from_secs(10);
        std::fs::OpenOptions::new()
            .write(true)
            .open(&entry1)
            .unwrap()
            .set_modified(recent)
            .unwrap();
        assert_eq!(
            load_flat_hit(
                &dir,
                FLAT_SPEC,
                &format!("{h1}.bin"),
                Duration::from_secs(3600)
            ),
            Some(vec![1, 2, 3])
        );
        let after_hit = std::fs::metadata(&entry1).unwrap().modified().unwrap();
        assert!(after_hit.duration_since(recent).unwrap() < Duration::from_secs(2));

        let old = SystemTime::UNIX_EPOCH + Duration::from_secs(1_000_000);
        std::fs::OpenOptions::new()
            .write(true)
            .open(&entry1)
            .unwrap()
            .set_modified(old)
            .unwrap();
        assert_eq!(
            load_flat_hit(
                &dir,
                FLAT_SPEC,
                &format!("{h1}.bin"),
                Duration::from_secs(3600)
            ),
            Some(vec![1, 2, 3])
        );
        assert!(std::fs::metadata(&entry1).unwrap().modified().unwrap() > old);

        save_flat(&dir, FLAT_SPEC, &format!("{h2}.bin"), &[4, 5]).unwrap();
        std::fs::OpenOptions::new()
            .write(true)
            .open(&entry1)
            .unwrap()
            .set_modified(old)
            .unwrap();
        save_flat(&dir, FLAT_SPEC, &format!("{h3}.bin"), &[6, 7]).unwrap();
        assert!(!entry1.exists());
        remove_flat_entry(&dir, FLAT_SPEC, &format!("{h2}.bin"));
        assert!(!flat_dir(&dir, FLAT_SPEC).join(format!("{h2}.bin")).exists());

        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn isolates_servers_supports_sync_and_unsynced_atomic_writes_and_cleans_corrupt_entries() {
        let (dir, store_path) = temp_store_path("roundtrip");
        save(&store_path, TEST_SPEC, "a.example:9987", "1.bin", &[1, 2]).unwrap();
        save(&store_path, SYNC_SPEC, "b.example:9987", "1.bin", &[9, 8]).unwrap();

        assert_eq!(
            load_hit(&store_path, TEST_SPEC, "a.example:9987", "1.bin"),
            Some(vec![1, 2])
        );
        assert_eq!(
            load_hit(&store_path, SYNC_SPEC, "b.example:9987", "1.bin"),
            Some(vec![9, 8])
        );
        assert_eq!(
            load_hit(&store_path, TEST_SPEC, "a.example:9987", "../evil.bin"),
            None
        );

        let s_dir = server_dir(&store_path, TEST_SPEC, "a.example:9987");
        std::fs::write(s_dir.join("empty.bin"), []).unwrap();
        std::fs::write(s_dir.join("huge.bin"), [7u8; 32]).unwrap();
        assert_eq!(
            load_hit(&store_path, TEST_SPEC, "a.example:9987", "empty.bin"),
            None
        );
        assert_eq!(
            load_hit(&store_path, TEST_SPEC, "a.example:9987", "huge.bin"),
            None
        );
        assert!(!s_dir.join("empty.bin").exists());
        assert!(!s_dir.join("huge.bin").exists());

        let has_tmp = std::fs::read_dir(&s_dir)
            .unwrap()
            .flatten()
            .any(|item| item.path().extension().and_then(|e| e.to_str()) == Some("tmp"));
        assert!(!has_tmp);

        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn evicts_oldest_by_count_and_bytes_and_refreshes_mtime_on_hit() {
        let (dir, store_path) = temp_store_path("lru");
        let s_dir = server_dir(&store_path, TEST_SPEC, "srv:9987");
        let base = SystemTime::UNIX_EPOCH + Duration::from_secs(1_000_000);

        for name in ["a.bin", "b.bin", "c.bin"] {
            save_with_limits(&store_path, TEST_SPEC, "srv:9987", name, &[1; 4], 10, 100).unwrap();
        }
        for (name, offset) in [("a.bin", 10u64), ("b.bin", 20), ("c.bin", 30)] {
            let file = std::fs::OpenOptions::new()
                .write(true)
                .open(s_dir.join(name))
                .unwrap();
            file.set_modified(base + Duration::from_secs(offset))
                .unwrap();
        }

        save_with_limits(&store_path, TEST_SPEC, "srv:9987", "d.bin", &[2; 4], 3, 100).unwrap();
        assert!(!s_dir.join("a.bin").exists());
        assert!(s_dir.join("b.bin").exists());
        assert!(s_dir.join("c.bin").exists());
        assert!(s_dir.join("d.bin").exists());

        for (name, offset) in [("b.bin", 10u64), ("c.bin", 20), ("d.bin", 30)] {
            let file = std::fs::OpenOptions::new()
                .write(true)
                .open(s_dir.join(name))
                .unwrap();
            file.set_modified(base + Duration::from_secs(offset))
                .unwrap();
        }
        assert_eq!(
            load_hit(&store_path, TEST_SPEC, "srv:9987", "b.bin"),
            Some(vec![1; 4])
        );
        save_with_limits(&store_path, TEST_SPEC, "srv:9987", "e.bin", &[5; 4], 10, 8).unwrap();
        assert!(!s_dir.join("c.bin").exists());
        assert!(!s_dir.join("d.bin").exists());
        assert!(s_dir.join("b.bin").exists());
        assert!(s_dir.join("e.bin").exists());

        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn remove_files_matching_prunes_and_moves_servers() {
        let (dir, store_path) = temp_store_path("ops");
        save(&store_path, TEST_SPEC, "a.example:9987", "u1.h1.bin", &[1]).unwrap();
        save(&store_path, TEST_SPEC, "a.example:9987", "u2.h1.bin", &[2]).unwrap();
        save(&store_path, TEST_SPEC, "gone.example:9987", "u1.bin", &[3]).unwrap();

        remove_files_matching(&store_path, TEST_SPEC, "a.example:9987", |name| {
            name.starts_with("u1.")
        });
        assert_eq!(
            load_hit(&store_path, TEST_SPEC, "a.example:9987", "u1.h1.bin"),
            None
        );
        assert_eq!(
            load_hit(&store_path, TEST_SPEC, "a.example:9987", "u2.h1.bin"),
            Some(vec![2])
        );

        prune_orphans(&store_path, TEST_SPEC, &["a.example:9987"]);
        assert!(!server_dir(&store_path, TEST_SPEC, "gone.example:9987").exists());

        move_server(&store_path, TEST_SPEC, "a.example:9987", "b.example:9987");
        assert_eq!(
            load_hit(&store_path, TEST_SPEC, "b.example:9987", "u2.h1.bin"),
            Some(vec![2])
        );
        remove_server(&store_path, TEST_SPEC, "b.example:9987");
        assert!(!server_dir(&store_path, TEST_SPEC, "b.example:9987").exists());

        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn clear_all_and_clear_flat_all_remove_only_target_cache_subdir() {
        let (dir, store_path) = temp_store_path("clear-all");
        let flat_spec = FlatCacheSpec {
            dir_name: "remote-images",
            max_entry_bytes: 1024,
            max_files: 16,
            max_bytes: 4096,
            sync_all: false,
        };
        save(&store_path, TEST_SPEC, "srv:9987", "a.bin", &[1, 2]).unwrap();
        save_flat(&dir, flat_spec, "r.bin", &[3, 4]).unwrap();

        let prefs = dir.join("preferences.json");
        let server_icons = dir.join("server-icons");
        let logs = dir.join("logs");
        let history = dir.join("history");
        let identities_dir = dir.join("identities");
        let identities_index = identities_dir.join("index.json");
        let default_key = identities_dir.join("default.key");
        let identity_avatars = dir.join("identity-avatars");
        let default_avatar = identity_avatars.join("default.bin");
        std::fs::create_dir_all(&server_icons).unwrap();
        std::fs::create_dir_all(&logs).unwrap();
        std::fs::create_dir_all(&history).unwrap();
        std::fs::create_dir_all(&identities_dir).unwrap();
        std::fs::create_dir_all(&identity_avatars).unwrap();
        std::fs::write(&prefs, b"{}").unwrap();
        std::fs::write(&identities_index, b"{}").unwrap();
        std::fs::write(&default_key, b"key").unwrap();
        std::fs::write(&default_avatar, b"avatar").unwrap();

        clear_all(&store_path, TEST_SPEC).unwrap();
        assert!(!dir.join(TEST_SPEC.dir_name).exists());
        assert!(dir.join(flat_spec.dir_name).exists());

        clear_flat_all(&dir, flat_spec).unwrap();
        assert!(!dir.join(flat_spec.dir_name).exists());

        // Second call is idempotent on missing directories.
        clear_all(&store_path, TEST_SPEC).unwrap();
        clear_flat_all(&dir, flat_spec).unwrap();

        assert!(prefs.exists());
        assert!(server_icons.exists());
        assert!(logs.exists());
        assert!(history.exists());
        assert!(identities_index.exists());
        assert!(default_key.exists());
        assert!(default_avatar.exists());

        let _ = std::fs::remove_dir_all(&dir);
    }
}
