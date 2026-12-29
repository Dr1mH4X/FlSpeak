//! 本机自头像快照：按身份 ID 分槽存储于 `<data_dir>/identity-avatars/<id>.bin`，
//! 读写与清理都由 `AvatarDiskQueue` 单一 FIFO 阻塞线程串行执行。

use std::io::ErrorKind;
use std::path::{Path, PathBuf};

use super::avatars::{MAX_AVATAR_BYTES, is_supported_image};
use super::cache;
use crate::identity::is_safe_identity_id;

const DIR_NAME: &str = "identity-avatars";
const LEGACY_FILE_NAME: &str = "identity-avatar.bin";

pub(crate) fn legacy_path(store_path: &Path) -> PathBuf {
    store_path.with_file_name(LEGACY_FILE_NAME)
}

pub(crate) fn dir_path(store_path: &Path) -> PathBuf {
    store_path.with_file_name(DIR_NAME)
}

pub(crate) fn path_for(store_path: &Path, identity_id: &str) -> Option<PathBuf> {
    if store_path.as_os_str().is_empty() || !is_safe_identity_id(identity_id) {
        return None;
    }
    Some(dir_path(store_path).join(format!("{identity_id}.bin")))
}

/// 读取并校验指定身份的自头像快照；非法 ID、缺失、损坏或超限时只记录警告并返回 `None`。
pub(crate) fn load(store_path: &Path, identity_id: &str) -> Option<Vec<u8>> {
    if store_path.as_os_str().is_empty() {
        return None;
    }
    let Some(path) = path_for(store_path, identity_id) else {
        tracing::warn!(
            target: "session",
            "ignoring self avatar snapshot load with an invalid identity id"
        );
        return None;
    };
    load_from_file(&path)
}

fn load_from_file(path: &Path) -> Option<Vec<u8>> {
    let metadata = match std::fs::metadata(path) {
        Ok(metadata) => metadata,
        Err(_) => return None,
    };
    if !metadata.is_file() || metadata.len() == 0 || metadata.len() > MAX_AVATAR_BYTES as u64 {
        tracing::warn!(
            target: "session",
            path = %path.display(),
            bytes = metadata.len(),
            "ignoring self avatar snapshot with an invalid size"
        );
        return None;
    }
    let bytes = match std::fs::read(path) {
        Ok(bytes) => bytes,
        Err(error) => {
            tracing::warn!(
                target: "session",
                path = %path.display(),
                error = %error,
                "failed to read self avatar snapshot"
            );
            return None;
        }
    };
    if bytes.len() > MAX_AVATAR_BYTES || !is_supported_image(&bytes) {
        tracing::warn!(
            target: "session",
            path = %path.display(),
            bytes = bytes.len(),
            "ignoring self avatar snapshot with an unsupported format"
        );
        return None;
    }
    Some(bytes)
}

pub(crate) fn save(store_path: &Path, identity_id: &str, bytes: &[u8]) -> Result<(), String> {
    if store_path.as_os_str().is_empty() {
        return Err("self avatar snapshot store path is empty".to_string());
    }
    let Some(path) = path_for(store_path, identity_id) else {
        return Err("invalid identity id for self avatar snapshot".to_string());
    };
    if bytes.is_empty() || bytes.len() > MAX_AVATAR_BYTES || !is_supported_image(bytes) {
        return Err("invalid self avatar snapshot".to_string());
    }
    cache::write_atomic(&path, bytes, false, "self avatar snapshot")
}

pub(super) fn clear(store_path: &Path, identity_id: &str) -> Result<(), String> {
    if store_path.as_os_str().is_empty() {
        return Ok(());
    }
    let Some(path) = path_for(store_path, identity_id) else {
        return Err("invalid identity id for self avatar snapshot".to_string());
    };
    match std::fs::remove_file(path) {
        Ok(()) => Ok(()),
        Err(error) if error.kind() == ErrorKind::NotFound => Ok(()),
        Err(error) => Err(format!(
            "failed to remove the self avatar snapshot: {error}"
        )),
    }
}

/// 幂等迁移旧单槽 `<data_dir>/identity-avatar.bin` 至 `<data_dir>/identity-avatars/<target_identity_id>.bin`。
///
/// 目标槽位已存在时绝不覆盖；任一 IO 失败只记警告，不中断主身份迁移流程。
pub(crate) fn migrate_legacy(store_path: &Path, target_identity_id: &str) {
    if store_path.as_os_str().is_empty() {
        return;
    }
    let legacy = legacy_path(store_path);
    if !legacy.exists() {
        return;
    }
    let Some(target) = path_for(store_path, target_identity_id) else {
        return;
    };
    if target.exists() {
        return;
    }
    let Some(bytes) = load_from_file(&legacy) else {
        return;
    };
    if let Err(err) = cache::write_atomic(&target, &bytes, false, "self avatar snapshot") {
        tracing::warn!(
            target: "session",
            identity_id = %target_identity_id,
            error = %err,
            "failed to migrate legacy self avatar snapshot"
        );
        return;
    }
    if let Err(err) = std::fs::remove_file(&legacy)
        && err.kind() != ErrorKind::NotFound
    {
        tracing::warn!(
            target: "session",
            error = %err,
            "migrated self avatar snapshot but failed to remove legacy identity-avatar.bin"
        );
    } else {
        tracing::info!(
            target: "session",
            identity_id = %target_identity_id,
            "migrated legacy identity-avatar.bin into identity-avatars/"
        );
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const PNG_HEADER: [u8; 16] = [
        0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44,
        0x52,
    ];
    const PNG_OTHER: [u8; 16] = [
        0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44,
        0x53,
    ];

    fn temp_store_path(label: &str) -> (PathBuf, PathBuf) {
        let dir = std::env::temp_dir().join(format!(
            "flspeak-self-avatar-{label}-{:x}",
            rand::random::<u64>()
        ));
        let _ = std::fs::create_dir_all(&dir);
        (dir.clone(), dir.join("preferences.json"))
    }

    #[test]
    fn saves_loads_isolates_and_clears_snapshots_per_identity() {
        let (dir, store_path) = temp_store_path("roundtrip");
        assert_eq!(load(&store_path, "default"), None);

        save(&store_path, "default", &PNG_HEADER).unwrap();
        save(&store_path, "work_1", &PNG_OTHER).unwrap();
        assert_eq!(load(&store_path, "default"), Some(PNG_HEADER.to_vec()));
        assert_eq!(load(&store_path, "work_1"), Some(PNG_OTHER.to_vec()));

        clear(&store_path, "default").unwrap();
        assert_eq!(load(&store_path, "default"), None);
        assert_eq!(load(&store_path, "work_1"), Some(PNG_OTHER.to_vec()));
        clear(&store_path, "default").unwrap();

        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn rejects_unsafe_identity_ids() {
        let (dir, store_path) = temp_store_path("unsafe-id");
        for bad in ["", ".", "..", "../escape", "a/b", "a\\b", "bad.id"] {
            assert_eq!(load(&store_path, bad), None);
            assert!(save(&store_path, bad, &PNG_HEADER).is_err());
            assert!(clear(&store_path, bad).is_err());
        }
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn rejected_or_oversized_files_load_as_none_without_deleting_them() {
        let (dir, store_path) = temp_store_path("invalid");
        let path = path_for(&store_path, "default").unwrap();
        std::fs::create_dir_all(path.parent().unwrap()).unwrap();

        std::fs::write(&path, b"not an image").unwrap();
        assert_eq!(load(&store_path, "default"), None);
        assert!(path.exists());

        std::fs::write(&path, vec![0u8; MAX_AVATAR_BYTES + 1]).unwrap();
        assert_eq!(load(&store_path, "default"), None);
        assert!(path.exists());

        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn save_is_atomic_and_rejects_invalid_payloads() {
        let (dir, store_path) = temp_store_path("atomic");
        let path = path_for(&store_path, "default").unwrap();

        assert!(save(&store_path, "default", b"not an image").is_err());
        assert!(!path.exists());

        save(&store_path, "default", &PNG_HEADER).unwrap();
        let leftovers = std::fs::read_dir(path.parent().unwrap())
            .unwrap()
            .flatten()
            .filter(|entry| entry.path().extension().and_then(|ext| ext.to_str()) == Some("tmp"))
            .count();
        assert_eq!(leftovers, 0);

        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn empty_store_path_is_a_safe_noop() {
        let empty = PathBuf::new();
        assert_eq!(load(&empty, "default"), None);
        assert!(save(&empty, "default", &PNG_HEADER).is_err());
        clear(&empty, "default").unwrap();
    }
}
