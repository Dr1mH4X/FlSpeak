//! 共享原子写盘原语：唯一临时文件 + 可选 `fsync` + Unix `0o600` 权限 + `rename` 覆盖 + 失败清理。

use std::io::Write;
use std::path::{Path, PathBuf};

/// 原子写盘策略。
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) struct AtomicWriteOptions {
    /// 是否在替换目标前调用 `sync_all`。
    pub sync_all: bool,
    /// Unix 下是否以 `0o600` 创建临时文件（用于身份、凭据、配置、聊天记录等敏感文件）。
    pub restrict_permissions: bool,
}

impl AtomicWriteOptions {
    /// 敏感文件默认策略：`fsync` + Unix `0o600`。
    pub const SENSITIVE: Self = Self {
        sync_all: true,
        restrict_permissions: true,
    };

    /// 缓存文件策略：按需 `fsync`，沿用进程默认权限掩码。
    pub const fn cache(sync_all: bool) -> Self {
        Self {
            sync_all,
            restrict_permissions: false,
        }
    }
}

/// 原子写盘失败错误。
#[derive(Debug, thiserror::Error)]
pub(crate) enum AtomicWriteError {
    #[error("target path is missing a file name")]
    MissingFileName,
    #[error("failed to create parent directory: {0}")]
    CreateDir(#[source] std::io::Error),
    #[error("failed to create temporary file: {0}")]
    CreateTemp(#[source] std::io::Error),
    #[error("failed to write temporary file: {0}")]
    Write(#[source] std::io::Error),
    #[error("failed to sync temporary file: {0}")]
    Sync(#[source] std::io::Error),
    #[error("failed to replace target file: {0}")]
    Replace(#[source] std::io::Error),
    #[error("atomic write worker task failed: {0}")]
    Worker(#[source] tokio::task::JoinError),
}

/// 同步原子写盘：在目标同目录创建唯一临时文件，写入（并按需落盘）后以 `rename` 原子替换目标。
///
/// 写入、落盘或替换任意阶段失败都会尽力删除临时文件，且不会在替换前删除旧目标文件。
pub(crate) fn write_atomic(
    path: &Path,
    bytes: &[u8],
    options: AtomicWriteOptions,
) -> Result<(), AtomicWriteError> {
    if let Some(parent) = path.parent()
        && !parent.as_os_str().is_empty()
    {
        std::fs::create_dir_all(parent).map_err(AtomicWriteError::CreateDir)?;
    }

    let file_name = path.file_name().ok_or(AtomicWriteError::MissingFileName)?;
    let mut temp_name = file_name.to_os_string();
    temp_name.push(format!(".{:032x}.tmp", rand::random::<u128>()));
    let temp = path.with_file_name(temp_name);

    let mut open_options = std::fs::OpenOptions::new();
    open_options.write(true).create_new(true);
    #[cfg(unix)]
    if options.restrict_permissions {
        use std::os::unix::fs::OpenOptionsExt;
        open_options.mode(0o600);
    }

    let mut file = open_options
        .open(&temp)
        .map_err(AtomicWriteError::CreateTemp)?;

    let outcome = (|| -> Result<(), AtomicWriteError> {
        file.write_all(bytes).map_err(AtomicWriteError::Write)?;
        if options.sync_all {
            file.sync_all().map_err(AtomicWriteError::Sync)?;
        }
        drop(file);
        std::fs::rename(&temp, path).map_err(AtomicWriteError::Replace)
    })();

    if let Err(err) = outcome {
        if let Err(cleanup) = std::fs::remove_file(&temp)
            && cleanup.kind() != std::io::ErrorKind::NotFound
        {
            tracing::warn!(
                target: "session",
                error = %cleanup,
                temp = %temp.display(),
                "failed to remove temporary file after failed atomic write"
            );
        }
        return Err(err);
    }

    Ok(())
}

/// 异步原子写盘：在阻塞线程池复用 [`write_atomic`]，避免双份实现分叉。
pub(crate) async fn write_atomic_async(
    path: PathBuf,
    bytes: Vec<u8>,
    options: AtomicWriteOptions,
) -> Result<(), AtomicWriteError> {
    tokio::task::spawn_blocking(move || write_atomic(&path, &bytes, options))
        .await
        .map_err(AtomicWriteError::Worker)?
}

#[cfg(test)]
mod tests {
    use super::*;

    fn temp_dir(tag: &str) -> PathBuf {
        std::env::temp_dir().join(format!(
            "flspeak-atomic-fs-{tag}-{:016x}",
            rand::random::<u64>()
        ))
    }

    #[test]
    fn sensitive_write_creates_parent_sets_0600_and_leaves_no_temp_files() {
        let dir = temp_dir("sensitive");
        let path = dir.join("nested").join("secret.bin");

        write_atomic(&path, b"top-secret", AtomicWriteOptions::SENSITIVE).unwrap();
        assert_eq!(std::fs::read(&path).unwrap(), b"top-secret");

        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            let mode = std::fs::metadata(&path).unwrap().permissions().mode() & 0o777;
            assert_eq!(mode, 0o600);
        }

        let entries: Vec<_> = std::fs::read_dir(path.parent().unwrap())
            .unwrap()
            .map(|entry| entry.unwrap().file_name())
            .collect();
        assert_eq!(entries, vec!["secret.bin"]);

        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn failed_replace_preserves_target_and_cleans_up_temp_file() {
        let dir = temp_dir("replace-fail");
        let target = dir.join("occupied");
        std::fs::create_dir_all(&target).unwrap();
        std::fs::write(target.join("keep"), b"original").unwrap();

        let err = write_atomic(&target, b"replacement", AtomicWriteOptions::SENSITIVE)
            .expect_err("replacing a non-empty directory must fail");
        assert!(matches!(err, AtomicWriteError::Replace(_)));
        assert_eq!(std::fs::read(target.join("keep")).unwrap(), b"original");

        let entries: Vec<_> = std::fs::read_dir(&dir)
            .unwrap()
            .map(|entry| entry.unwrap().file_name())
            .collect();
        assert_eq!(entries, vec!["occupied"]);

        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn missing_file_name_returns_error() {
        let err = write_atomic(Path::new("/"), b"data", AtomicWriteOptions::cache(false))
            .expect_err("root path has no file name");
        assert!(matches!(err, AtomicWriteError::MissingFileName));
    }

    #[tokio::test]
    async fn async_write_delegates_to_shared_implementation() {
        let dir = temp_dir("async");
        let path = dir.join("state.json");

        write_atomic_async(
            path.clone(),
            b"{\"ok\":true}".to_vec(),
            AtomicWriteOptions::SENSITIVE,
        )
        .await
        .unwrap();

        assert_eq!(tokio::fs::read(&path).await.unwrap(), b"{\"ok\":true}");
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            let mode = tokio::fs::metadata(&path)
                .await
                .unwrap()
                .permissions()
                .mode()
                & 0o777;
            assert_eq!(mode, 0o600);
        }

        let _ = std::fs::remove_dir_all(&dir);
    }
}
