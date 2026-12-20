//! Built-in and user-imported local sound cue cache and atomic file store.

use std::collections::{BTreeMap, HashMap};
use std::path::{Component, Path, PathBuf};
use std::sync::Arc;

use audio::cues::{
    CueDecodeError, MAX_CUE_DURATION_SECS, MAX_CUE_FILE_BYTES, SoundCueKind, decode_cue_bytes,
};

use crate::SessionError;
use crate::settings::secrets::write_atomic_0600;

/// Returns the app-managed directory storing imported custom sound cue files.
pub fn sound_cues_dir(store_path: &Path) -> PathBuf {
    store_path
        .parent()
        .filter(|p| !p.as_os_str().is_empty())
        .unwrap_or_else(|| Path::new("."))
        .join("sound_cues")
}

/// Validates that a persisted custom cue filename is a single safe path segment.
pub fn is_safe_cue_filename(name: &str) -> bool {
    if name.is_empty()
        || name.contains('/')
        || name.contains('\\')
        || name.contains('\0')
        || name.contains("..")
    {
        return false;
    }
    let mut components = Path::new(name).components();
    matches!(components.next(), Some(Component::Normal(_))) && components.next().is_none()
}

/// In-memory decoded PCM cache for built-in and custom sound cues.
#[derive(Default)]
pub struct SoundCueStore {
    builtins: HashMap<SoundCueKind, Arc<[f32]>>,
    custom: HashMap<SoundCueKind, Arc<[f32]>>,
}

impl SoundCueStore {
    pub fn new() -> Self {
        Self::default()
    }

    pub fn set_builtin(&mut self, kind: SoundCueKind, samples: Arc<[f32]>) {
        self.builtins.insert(kind, samples);
    }

    pub fn set_custom(&mut self, kind: SoundCueKind, samples: Arc<[f32]>) {
        self.custom.insert(kind, samples);
    }

    pub fn remove_custom(&mut self, kind: SoundCueKind) {
        self.custom.remove(&kind);
    }

    pub fn resolve(&self, kind: SoundCueKind) -> Option<Arc<[f32]>> {
        self.custom
            .get(&kind)
            .or_else(|| self.builtins.get(&kind))
            .cloned()
    }
}

fn map_decode_error(err: CueDecodeError) -> SessionError {
    match err {
        CueDecodeError::TooLarge { max, .. } => SessionError::SoundCueTooLarge { max_bytes: max },
        CueDecodeError::TooLong { max_secs } => SessionError::SoundCueTooLong { max_secs },
        CueDecodeError::UnsupportedFormat(detail) => {
            SessionError::SoundCueUnsupportedFormat(detail)
        }
    }
}

fn safe_extension(path: &Path) -> String {
    path.extension()
        .and_then(|ext| ext.to_str())
        .map(|ext| ext.trim().to_ascii_lowercase())
        .filter(|ext| {
            !ext.is_empty() && ext.len() <= 8 && ext.bytes().all(|b| b.is_ascii_alphanumeric())
        })
        .unwrap_or_else(|| "cue".to_string())
}

/// Decodes built-in cue bytes off the actor thread.
pub(crate) fn decode_builtin_cues_blocking(
    assets: Vec<(String, Vec<u8>)>,
) -> Vec<(SoundCueKind, Arc<[f32]>)> {
    let mut decoded = Vec::with_capacity(assets.len());
    for (cue_id, bytes) in assets {
        let Some(kind) = SoundCueKind::from_id(&cue_id) else {
            tracing::warn!(target: "session", cue_id = %cue_id, "ignoring unknown built-in sound cue id");
            continue;
        };
        match decode_cue_bytes(&bytes, Some("ogg")) {
            Ok(pcm) => decoded.push((kind, Arc::from(pcm))),
            Err(err) => {
                tracing::warn!(
                    target: "session",
                    cue_id = %cue_id,
                    error = %err,
                    "failed to decode built-in sound cue"
                );
            }
        }
    }
    decoded
}

/// Validates, decodes, and atomically copies a custom sound cue file into the app store.
pub fn import_custom_cue_blocking(
    store_path: &Path,
    kind: SoundCueKind,
    source_path: &Path,
) -> Result<(String, Arc<[f32]>), SessionError> {
    let meta = std::fs::metadata(source_path)
        .map_err(|err| SessionError::SoundCueUnsupportedFormat(err.to_string()))?;
    if !meta.is_file() {
        return Err(SessionError::SoundCueUnsupportedFormat(
            "selected path is not a regular file".into(),
        ));
    }
    if meta.len() > MAX_CUE_FILE_BYTES as u64 {
        return Err(SessionError::SoundCueTooLarge {
            max_bytes: MAX_CUE_FILE_BYTES,
        });
    }
    let bytes = std::fs::read(source_path)
        .map_err(|err| SessionError::SoundCueUnsupportedFormat(err.to_string()))?;
    if bytes.len() > MAX_CUE_FILE_BYTES {
        return Err(SessionError::SoundCueTooLarge {
            max_bytes: MAX_CUE_FILE_BYTES,
        });
    }

    let ext = safe_extension(source_path);
    let pcm = decode_cue_bytes(&bytes, Some(&ext)).map_err(map_decode_error)?;
    let filename = format!("{}.{ext}", kind.id());
    if !is_safe_cue_filename(&filename) {
        return Err(SessionError::SoundCueUnsupportedFormat(
            "invalid destination cue filename".into(),
        ));
    }

    let dir = sound_cues_dir(store_path);
    std::fs::create_dir_all(&dir)
        .map_err(|err| SessionError::Storage(format!("failed to create sound_cues dir: {err}")))?;
    let dest = dir.join(&filename);
    write_atomic_0600(&dest, &bytes)
        .map_err(|err| SessionError::Storage(format!("failed to save custom sound cue: {err}")))?;

    // Clean up any stale file for the same cue id with a previous extension.
    let prefix = format!("{}.", kind.id());
    if let Ok(entries) = std::fs::read_dir(&dir) {
        for entry in entries.flatten() {
            let name = entry.file_name();
            let name_str = name.to_string_lossy();
            if name_str.starts_with(&prefix) && name_str != filename {
                let _ = std::fs::remove_file(entry.path());
            }
        }
    }

    Ok((filename, Arc::from(pcm)))
}

/// Removes a previously imported custom sound cue file after validating its filename.
pub fn remove_custom_cue_file(store_path: &Path, filename: &str) -> Result<(), SessionError> {
    if !is_safe_cue_filename(filename) {
        return Err(SessionError::SoundCueUnsupportedFormat(
            "invalid custom cue filename".into(),
        ));
    }
    let path = sound_cues_dir(store_path).join(filename);
    match std::fs::remove_file(&path) {
        Ok(()) => Ok(()),
        Err(err) if err.kind() == std::io::ErrorKind::NotFound => Ok(()),
        Err(err) => Err(SessionError::Storage(format!(
            "failed to remove custom sound cue: {err}"
        ))),
    }
}

/// Loads persisted custom cues on startup, skipping corrupt or missing entries cleanly.
pub(crate) fn load_custom_cues_blocking(
    store_path: &Path,
    custom_files: &BTreeMap<String, String>,
) -> Vec<(SoundCueKind, Arc<[f32]>)> {
    let dir = sound_cues_dir(store_path);
    let mut loaded = Vec::new();
    for (cue_id, filename) in custom_files {
        let Some(kind) = SoundCueKind::from_id(cue_id) else {
            continue;
        };
        if !is_safe_cue_filename(filename) {
            continue;
        }
        let path = dir.join(filename);
        let Ok(meta) = std::fs::metadata(&path) else {
            tracing::warn!(target: "session", cue_id = %cue_id, "persisted custom sound cue file is missing");
            continue;
        };
        if !meta.is_file() || meta.len() > MAX_CUE_FILE_BYTES as u64 {
            tracing::warn!(
                target: "session",
                cue_id = %cue_id,
                max_bytes = MAX_CUE_FILE_BYTES,
                "persisted custom sound cue file exceeds size limit"
            );
            continue;
        }
        let Ok(bytes) = std::fs::read(&path) else {
            continue;
        };
        let ext = path.extension().and_then(|e| e.to_str());
        match decode_cue_bytes(&bytes, ext) {
            Ok(pcm) => loaded.push((kind, Arc::from(pcm))),
            Err(err) => {
                tracing::warn!(
                    target: "session",
                    cue_id = %cue_id,
                    max_secs = MAX_CUE_DURATION_SECS,
                    error = %err,
                    "failed to load persisted custom sound cue"
                );
            }
        }
    }
    loaded
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn safe_cue_filename_rejects_traversal_and_separators() {
        assert!(is_safe_cue_filename("poke.ogg"));
        assert!(is_safe_cue_filename("channel_join.wav"));
        assert!(!is_safe_cue_filename(""));
        assert!(!is_safe_cue_filename("../poke.ogg"));
        assert!(!is_safe_cue_filename("sub/poke.ogg"));
        assert!(!is_safe_cue_filename("sub\\poke.ogg"));
        assert!(!is_safe_cue_filename("poke..ogg"));
        assert!(!is_safe_cue_filename("poke.ogg\0"));
    }

    #[test]
    fn import_replace_and_remove_custom_cue_atomically() {
        let dir = std::env::temp_dir().join(format!(
            "flspeak-sound-cue-store-{:x}",
            rand::random::<u64>()
        ));
        std::fs::create_dir_all(&dir).expect("create temp dir");
        let store_path = dir.join("preferences.json");

        let build_wav = |samples: &[i16]| -> Vec<u8> {
            let data_bytes = (samples.len() * 2) as u32;
            let mut out = Vec::with_capacity(44 + data_bytes as usize);
            out.extend_from_slice(b"RIFF");
            out.extend_from_slice(&(36 + data_bytes).to_le_bytes());
            out.extend_from_slice(b"WAVEfmt ");
            out.extend_from_slice(&16u32.to_le_bytes());
            out.extend_from_slice(&1u16.to_le_bytes());
            out.extend_from_slice(&1u16.to_le_bytes());
            out.extend_from_slice(&48_000u32.to_le_bytes());
            out.extend_from_slice(&(48_000u32 * 2).to_le_bytes());
            out.extend_from_slice(&2u16.to_le_bytes());
            out.extend_from_slice(&16u16.to_le_bytes());
            out.extend_from_slice(b"data");
            out.extend_from_slice(&data_bytes.to_le_bytes());
            for &s in samples {
                out.extend_from_slice(&s.to_le_bytes());
            }
            out
        };

        let src_wav = dir.join("custom.wav");
        std::fs::write(&src_wav, build_wav(&[1000i16; 960])).expect("write wav");
        let (filename, pcm) = import_custom_cue_blocking(&store_path, SoundCueKind::Poke, &src_wav)
            .expect("import wav");
        assert_eq!(filename, "poke.wav");
        assert_eq!(pcm.len(), 960 * 2);
        assert!(sound_cues_dir(&store_path).join("poke.wav").exists());

        // Replacing with an .ogg file removes the stale .wav entry.
        let src_ogg = PathBuf::from(env!("CARGO_MANIFEST_DIR"))
            .join("..")
            .join("..")
            .join("assets")
            .join("sounds")
            .join("poke.ogg");
        let (next_filename, _) =
            import_custom_cue_blocking(&store_path, SoundCueKind::Poke, &src_ogg)
                .expect("replace with ogg");
        assert_eq!(next_filename, "poke.ogg");
        assert!(!sound_cues_dir(&store_path).join("poke.wav").exists());
        assert!(sound_cues_dir(&store_path).join("poke.ogg").exists());

        // Oversized file fails before copy.
        let huge = dir.join("huge.wav");
        std::fs::write(&huge, vec![0u8; MAX_CUE_FILE_BYTES + 1]).expect("write huge");
        assert!(matches!(
            import_custom_cue_blocking(&store_path, SoundCueKind::Poke, &huge),
            Err(SessionError::SoundCueTooLarge { .. })
        ));

        // Remove cleans up persisted file and rejects unsafe names.
        assert!(remove_custom_cue_file(&store_path, "../escape.ogg").is_err());
        remove_custom_cue_file(&store_path, "poke.ogg").expect("remove custom");
        assert!(!sound_cues_dir(&store_path).join("poke.ogg").exists());

        let _ = std::fs::remove_dir_all(&dir);
    }
}
