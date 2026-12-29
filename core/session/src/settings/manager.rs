//! 设置存储：整仓只有这里对设置 JSON 做文件 IO 与序列化。

use std::collections::BTreeMap;
use std::path::{Path, PathBuf};
use std::sync::OnceLock;

use parking_lot::RwLock;
use serde::Serialize;
use server::ServerProfile;

use crate::settings::schema::{
    AppSettings, AudioSettings, ImageUploadSettings, ResolvedImageUploadSettings, UiSettings,
};
#[cfg(test)]
use crate::settings::secrets::SecretDriver;
use crate::settings::secrets::{
    ImageHostSecrets, SecretStore, SecretStoreError, ServerSecrets, write_atomic_0600,
};

static SETTINGS_MANAGER: OnceLock<SettingsManager> = OnceLock::new();
type AudioListener = Box<dyn Fn(&AudioSettings) -> bool + Send + Sync>;
static AUDIO_LISTENERS: OnceLock<RwLock<Vec<AudioListener>>> = OnceLock::new();
type ShowServerQueryClientsListener = Box<dyn Fn(bool) -> bool + Send + Sync>;
static SHOW_SERVER_QUERY_CLIENTS_LISTENERS: OnceLock<RwLock<Vec<ShowServerQueryClientsListener>>> =
    OnceLock::new();

/// 跨 FFI 暴露给 Dart 的非敏感配置视图（显式剥离 `network`）。
#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct PublicSettingsSnapshot<'a> {
    schema_version: u32,
    audio: &'a AudioSettings,
    ui: &'a UiSettings,
}

/// 设置管理器。
pub struct SettingsManager {
    path: RwLock<PathBuf>,
    secrets: RwLock<SecretStore>,
    inner: RwLock<AppSettings>,
}

impl SettingsManager {
    fn listeners() -> &'static RwLock<Vec<AudioListener>> {
        AUDIO_LISTENERS.get_or_init(|| RwLock::new(Vec::new()))
    }

    /// 订阅音频设置变更；返回 `false` 时自动注销监听器。
    pub fn subscribe_audio(listener: impl Fn(&AudioSettings) -> bool + Send + Sync + 'static) {
        Self::listeners().write().push(Box::new(listener));
    }

    fn notify_audio_listeners(audio: &AudioSettings) {
        Self::listeners().write().retain(|listener| listener(audio));
    }

    fn show_server_query_clients_listeners() -> &'static RwLock<Vec<ShowServerQueryClientsListener>>
    {
        SHOW_SERVER_QUERY_CLIENTS_LISTENERS.get_or_init(|| RwLock::new(Vec::new()))
    }

    /// 订阅「显示 ServerQuery 客户端」开关变更；返回 `false` 时自动注销监听器。
    pub fn subscribe_show_server_query_clients(
        listener: impl Fn(bool) -> bool + Send + Sync + 'static,
    ) {
        Self::show_server_query_clients_listeners()
            .write()
            .push(Box::new(listener));
    }

    fn notify_show_server_query_clients_listeners(enabled: bool) {
        Self::show_server_query_clients_listeners()
            .write()
            .retain(|listener| listener(enabled));
    }

    fn paths_match(a: &Path, b: &Path) -> bool {
        if a == b {
            return true;
        }
        match (std::fs::canonicalize(a), std::fs::canonicalize(b)) {
            (Ok(ca), Ok(cb)) => ca == cb,
            _ => false,
        }
    }

    /// 若全局设置单例已指向同一配置文件路径，直接复用内存实例（零磁盘与钥匙串 IO）；
    /// 否则执行完整初始化（首次启动或切换路径）。
    pub fn ensure_initialized(path: PathBuf) -> Result<&'static Self, String> {
        if let Some(existing) = SETTINGS_MANAGER.get() {
            let same_path = {
                let current = existing.path.read();
                Self::paths_match(&current, &path)
            };
            if same_path {
                return Ok(existing);
            }
        }
        Self::init(path)
    }

    /// 初始化或重置全局设置单例（幂等设计，兼容 Flutter Hot Restart）。
    ///
    /// 若单例已存在，将重新读取 `path` 处的配置文件与受保护凭据库并更新内存缓存，返回已有的单例。
    pub fn init(path: PathBuf) -> Result<&'static Self, String> {
        let dir = path
            .parent()
            .map(Path::to_path_buf)
            .unwrap_or_else(|| PathBuf::from("."));
        let secret_store = SecretStore::open_for_current_platform(dir);
        Self::init_with_store(path, secret_store)
    }

    #[cfg(test)]
    pub(crate) fn init_with_driver(
        path: PathBuf,
        driver: SecretDriver,
    ) -> Result<&'static Self, String> {
        let dir = path
            .parent()
            .map(Path::to_path_buf)
            .unwrap_or_else(|| PathBuf::from("."));
        let secret_store = SecretStore::open(dir, driver);
        Self::init_with_store(path, secret_store)
    }

    fn init_with_store(path: PathBuf, secret_store: SecretStore) -> Result<&'static Self, String> {
        let (loaded, secret_store) = Self::load_with_store(&path, secret_store)?;

        if let Some(existing) = SETTINGS_MANAGER.get() {
            {
                let mut path_guard = existing.path.write();
                *path_guard = path;
                let mut secrets_guard = existing.secrets.write();
                *secrets_guard = secret_store;
                let mut guard = existing.inner.write();
                *guard = loaded.clone();
            }
            Self::notify_audio_listeners(&loaded.audio);
            Self::notify_show_server_query_clients_listeners(loaded.ui.show_server_query_clients);
            return Ok(existing);
        }

        let manager = Self {
            path: RwLock::new(path),
            secrets: RwLock::new(secret_store),
            inner: RwLock::new(loaded.clone()),
        };

        let _ = SETTINGS_MANAGER.set(manager);
        Self::notify_audio_listeners(&loaded.audio);
        Self::notify_show_server_query_clients_listeners(loaded.ui.show_server_query_clients);
        SETTINGS_MANAGER
            .get()
            .ok_or_else(|| "failed to initialize the SettingsManager singleton".to_string())
    }

    /// 本地加密凭据库当前是否处于 `Locked` 状态。
    pub fn is_secrets_locked() -> bool {
        Self::global().is_ok_and(|manager| manager.secrets.read().is_locked())
    }

    /// 若凭据库处于 `Locked` 状态，返回原因描述（供日志诊断用）。
    pub fn secrets_lock_reason() -> Option<String> {
        Self::global()
            .ok()
            .and_then(|manager| manager.secrets.read().lock_reason().map(str::to_string))
    }

    /// 原子保存图片上传设置：
    /// - 敏感字段（`cloud_cdk`、`http_put_token`）仅写入受保护 `SecretStore`；
    /// - 非敏感字段（`mode`、`mode_explicit`、`http_put_upload_base`、`http_put_public_base`）仅写入 `preferences.json`；
    /// - 当凭据库处于 `Locked` 状态且请求修改敏感字段时返回 `SecretStoreError::Locked`，不修改非敏感配置。
    pub fn save_image_upload_settings(
        next: ResolvedImageUploadSettings,
    ) -> Result<ResolvedImageUploadSettings, SecretStoreError> {
        let manager = Self::global().map_err(SecretStoreError::Io)?;
        let path_guard = manager.path.read();
        let mut secrets_guard = manager.secrets.write();
        let mut inner_guard = manager.inner.write();

        let cloud_cdk = next
            .cloud_cdk
            .map(|v| v.trim().to_string())
            .filter(|v| !v.is_empty());
        let upload_base = next
            .http_put_upload_base
            .map(|v| v.trim().to_string())
            .filter(|v| !v.is_empty());
        let public_base = next
            .http_put_public_base
            .map(|v| v.trim().to_string())
            .filter(|v| !v.is_empty());
        let (http_put_upload_base, http_put_public_base, http_put_token) =
            match (upload_base, public_base) {
                (Some(u), Some(p)) => (
                    Some(u),
                    Some(p),
                    next.http_put_token
                        .map(|v| v.trim().to_string())
                        .filter(|v| !v.is_empty()),
                ),
                _ => (None, None, None),
            };

        let next_secrets = ImageHostSecrets {
            cloud_cdk: cloud_cdk.clone(),
            http_put_token: http_put_token.clone(),
        }
        .normalized();
        if next_secrets != *secrets_guard.image_host() {
            secrets_guard.set_image_host(next_secrets)?;
        }

        let next_public = ImageUploadSettings {
            mode: next.mode,
            mode_explicit: next.mode_explicit,
            http_put_upload_base: http_put_upload_base.clone(),
            http_put_public_base: http_put_public_base.clone(),
        };
        let mut candidate = inner_guard.clone();
        candidate.image_upload = next_public;
        if candidate != *inner_guard || !path_guard.exists() {
            Self::save_atomic(&path_guard, &candidate).map_err(SecretStoreError::Io)?;
            *inner_guard = candidate;
        }

        Ok(ResolvedImageUploadSettings {
            mode: next.mode,
            mode_explicit: next.mode_explicit,
            http_put_upload_base,
            http_put_public_base,
            http_put_token,
            cloud_cdk,
        })
    }

    /// 从内存快照合并返回图片上传设置与受保护凭据（零磁盘 IO、零钥匙串调用）。
    pub fn get_image_upload_settings() -> Result<ResolvedImageUploadSettings, String> {
        let manager = Self::global()?;
        let secrets_guard = manager.secrets.read();
        let inner_guard = manager.inner.read();
        let image_secrets = secrets_guard.image_host();
        Ok(ResolvedImageUploadSettings {
            mode: inner_guard.image_upload.mode,
            mode_explicit: inner_guard.image_upload.mode_explicit,
            http_put_upload_base: inner_guard.image_upload.http_put_upload_base.clone(),
            http_put_public_base: inner_guard.image_upload.http_put_public_base.clone(),
            http_put_token: image_secrets.http_put_token.clone(),
            cloud_cdk: image_secrets.cloud_cdk.clone(),
        })
    }

    /// 原子保存服务器档案与加密凭据：
    /// - 当凭据库处于 `Locked` 状态且请求修改/写入/清除任一敏感凭据时，拒绝写入并返回 `SecretStoreError::Locked`；
    /// - 先原子写入并读回校验加密凭据文件，再原子写入剥离敏感字段后的 `preferences.json`。
    pub fn save_servers(
        profiles: Vec<ServerProfile>,
        secret_mutated: bool,
    ) -> Result<(), SecretStoreError> {
        let manager = Self::global().map_err(SecretStoreError::Io)?;
        let path_guard = manager.path.read();
        let mut secrets_guard = manager.secrets.write();
        let mut inner_guard = manager.inner.write();

        let next_secrets = extract_secrets_map(&profiles);
        if secret_mutated || (!secrets_guard.is_locked() && next_secrets != *secrets_guard.all()) {
            secrets_guard.replace_all(next_secrets)?;
        }

        let mut candidate = inner_guard.clone();
        candidate.network.servers = profiles;
        Self::save_atomic(&path_guard, &candidate).map_err(SecretStoreError::Io)?;
        *inner_guard = candidate;
        Ok(())
    }

    /// 显式重置本地凭据库：归档旧密文为 `.bak`，重建主密钥与空库，并清空内存档案中的敏感字段。
    pub fn reset_secret_store() -> Result<Vec<ServerProfile>, SecretStoreError> {
        let manager = Self::global().map_err(SecretStoreError::Io)?;
        let _path_guard = manager.path.read();
        let mut secrets_guard = manager.secrets.write();
        let mut inner_guard = manager.inner.write();

        let backup = secrets_guard.reset()?;
        if let Some(backup_path) = backup {
            tracing::info!(
                target: "session",
                backup = %backup_path.display(),
                "archived locked secret store and initialized fresh master key"
            );
        } else {
            tracing::info!(target: "session", "initialized fresh secret store");
        }
        for profile in &mut inner_guard.network.servers {
            *profile = profile.stripped_secrets();
        }
        Ok(inner_guard.network.servers.clone())
    }

    /// 获取全局已初始化的单例引用。
    pub fn global() -> Result<&'static Self, String> {
        SETTINGS_MANAGER
            .get()
            .ok_or_else(|| "SettingsManager is not initialized; call init(path) first".to_string())
    }

    /// 设置文件所在目录，供同级的更新缓存等旁路文件使用。
    pub(crate) fn data_dir() -> Result<PathBuf, String> {
        let manager = Self::global()?;
        let path_guard = manager.path.read();
        path_guard
            .parent()
            .map(Path::to_path_buf)
            .ok_or_else(|| "settings file has no parent directory".to_string())
    }

    /// 只读访问当前设置快照。
    pub fn with<R, F: FnOnce(&AppSettings) -> R>(f: F) -> Result<R, String> {
        let manager = Self::global()?;
        let guard = manager.inner.read();
        Ok(f(&guard))
    }

    /// 克隆一份完整的当前设置对象。
    pub fn get() -> Result<AppSettings, String> {
        Self::with(|settings| settings.clone())
    }

    /// 修改设置并执行原子写盘保存。
    pub fn update<R, F: FnOnce(&mut AppSettings) -> R>(f: F) -> Result<R, String> {
        Self::update_with_notify(f, true)
    }

    fn update_with_notify<R, F: FnOnce(&mut AppSettings) -> R>(
        f: F,
        notify_audio: bool,
    ) -> Result<R, String> {
        let manager = Self::global()?;
        let (result, changed_audio, changed_show_server_query) = {
            let path_guard = manager.path.read();
            let mut guard = manager.inner.write();

            let prev_settings = guard.clone();
            let result = f(&mut guard);
            if *guard != prev_settings || !path_guard.exists() {
                Self::save_atomic(&path_guard, &guard)?;
            }
            let changed_audio =
                (notify_audio && guard.audio != prev_settings.audio).then(|| guard.audio.clone());
            let changed_show_server_query = (guard.ui.show_server_query_clients
                != prev_settings.ui.show_server_query_clients)
                .then_some(guard.ui.show_server_query_clients);
            (result, changed_audio, changed_show_server_query)
        };
        if let Some(audio) = changed_audio {
            Self::notify_audio_listeners(&audio);
        }
        if let Some(enabled) = changed_show_server_query {
            Self::notify_show_server_query_clients_listeners(enabled);
        }
        Ok(result)
    }

    /// 局部更新 UI 设置，避免覆盖网络或服务器状态。
    pub fn update_ui<R, F: FnOnce(&mut UiSettings) -> R>(f: F) -> Result<R, String> {
        Self::update(|settings| {
            let res = f(&mut settings.ui);
            settings.ui.normalize_nickname();
            settings.ui.sync_ptt_hotkey();
            res
        })
    }

    /// 局部更新音频设置。
    pub fn update_audio<R, F: FnOnce(&mut AudioSettings) -> R>(f: F) -> Result<R, String> {
        Self::update(|settings| f(&mut settings.audio))
    }

    /// 由会话 Actor 更新已生效的音频设备 ID 并原子写盘，不反向触发音频设置监听循环。
    pub(crate) fn update_audio_devices(
        input: Option<String>,
        output: Option<String>,
    ) -> Result<(), String> {
        Self::update_with_notify(
            |settings| {
                settings.audio.input_device_id = input;
                settings.audio.output_device_id = output;
            },
            false,
        )
    }

    /// 由会话 Actor 更新隐式按设备记忆的麦克风增益表并原子写盘，不反向触发监听循环。
    pub(crate) fn update_mic_gains(
        mic_gains: Vec<super::schema::DeviceMicGain>,
    ) -> Result<(), String> {
        Self::update_with_notify(
            |settings| {
                settings.audio.mic_gains = mic_gains;
                settings.audio.normalize_mic_gains();
            },
            false,
        )
    }

    /// 由会话 Actor 更新按成员 UID 记忆的本地音量与本地静音表并原子写盘，不反向触发监听循环。
    pub(crate) fn update_member_audio(
        member_audio: Vec<super::schema::MemberAudioOverride>,
    ) -> Result<(), String> {
        Self::update_with_notify(
            |settings| {
                settings.audio.member_audio = member_audio;
                settings.audio.normalize_member_audio();
            },
            false,
        )
    }

    /// 由会话 Actor 更新提示音设置并原子写盘，不反向触发监听循环。
    pub(crate) fn update_sound_cues(
        sound_cues: super::schema::SoundCuesSettings,
    ) -> Result<(), String> {
        Self::update_with_notify(
            |settings| {
                settings.audio.sound_cues = sound_cues;
                settings.audio.normalize_sound_cues();
            },
            false,
        )
    }

    /// 获取面向 Dart 的非敏感配置 JSON（严格剥离 `network` 与凭据）。
    pub fn get_json() -> Result<String, String> {
        let settings = Self::get()?;
        Self::serialize_public_json(&settings)
    }

    fn serialize_public_json(settings: &AppSettings) -> Result<String, String> {
        let view = PublicSettingsSnapshot {
            schema_version: settings.schema_version,
            audio: &settings.audio,
            ui: &settings.ui,
        };
        serde_json::to_string(&view).map_err(|e| format!("failed to serialize settings: {e}"))
    }

    /// 合并更新 UI 设置与可选音频降噪开关，单次原子落盘并返回归一化后的非敏感配置 JSON。
    pub fn update_preferences_from_json(
        ui_json: &str,
        noise_suppression: Option<bool>,
    ) -> Result<String, String> {
        let mut ui: UiSettings = serde_json::from_str(ui_json)
            .map_err(|e| format!("failed to deserialize UI settings: {e}"))?;
        ui.normalize_nickname();
        ui.normalize_hotkeys();
        ui.normalize_collapsed_channels();
        let snapshot = Self::update(|settings| {
            settings.ui = ui;
            settings.ui.normalize_nickname();
            settings.ui.sync_ptt_hotkey();
            settings.ui.normalize_collapsed_channels();
            if let Some(enabled) = noise_suppression {
                settings.audio.noise_suppression = enabled;
            }
            settings.clone()
        })?;
        Self::serialize_public_json(&snapshot)
    }

    /// 从 JSON 字符串更新 UI 设置并原子写盘（严格由 manager 内部反序列化）。
    pub fn update_ui_from_json(json: &str) -> Result<(), String> {
        let mut ui: UiSettings = serde_json::from_str(json)
            .map_err(|e| format!("failed to deserialize UI settings: {e}"))?;
        ui.normalize_nickname();
        ui.normalize_hotkeys();
        ui.normalize_collapsed_channels();
        Self::update_ui(|current| {
            *current = ui;
        })
    }

    /// 从 JSON 字符串更新音频设置并原子写盘（保留 Actor 管理的设备 ID、增益记忆、成员本地音频与提示音配置）。
    pub fn update_audio_from_json(json: &str) -> Result<(), String> {
        let audio: AudioSettings = serde_json::from_str(json)
            .map_err(|e| format!("failed to deserialize audio settings: {e}"))?;
        Self::update_audio(|current| {
            let input_device_id = current.input_device_id.clone();
            let output_device_id = current.output_device_id.clone();
            let mic_gains = current.mic_gains.clone();
            let member_audio = current.member_audio.clone();
            let sound_cues = current.sound_cues.clone();
            *current = audio;
            current.input_device_id = input_device_id;
            current.output_device_id = output_device_id;
            current.mic_gains = mic_gains;
            current.member_audio = member_audio;
            current.sound_cues = sound_cues;
        })
    }

    /// 加载配置并按严格顺序完成旧明文凭据迁移：
    /// 先原子写完并校验 `secrets.enc`（Linux / macOS ad-hoc 为 `secrets.json`），再原子重写剥离凭据后的 `preferences.json`。
    fn load_with_store(
        path: &Path,
        mut secret_store: SecretStore,
    ) -> Result<(AppSettings, SecretStore), String> {
        let (mut settings, needs_save) = Self::parse_settings_file(path)?;
        let legacy_secrets = extract_secrets_map(&settings.network.servers);

        if !legacy_secrets.is_empty() {
            match secret_store.migrate_legacy_secrets(legacy_secrets) {
                Ok(()) => {
                    // 仅在受保护凭据文件写盘并读回校验成功后，才剥离并重写 preferences.json。
                    let migrated = settings.network.servers.len();
                    for profile in &mut settings.network.servers {
                        *profile = profile.stripped_secrets();
                    }
                    Self::save_atomic(path, &settings)?;
                    tracing::info!(
                        target: "session",
                        servers = migrated,
                        "migrated legacy plaintext server secrets into the protected store"
                    );
                }
                Err(err) => {
                    // 迁移失败绝不擦除旧 preferences.json，避免凭据永久丢失。
                    tracing::warn!(
                        target: "session",
                        error = %err,
                        "failed to migrate legacy plaintext server secrets; keeping original preferences.json intact"
                    );
                }
            }
        } else if needs_save {
            Self::save_atomic(path, &settings)?;
        }

        // 用受保护凭据库向内存档案水合敏感字段（磁盘上的 preferences.json 始终无明文）。
        if !secret_store.is_locked() {
            for profile in &mut settings.network.servers {
                if let Some(entry) = secret_store.get(&profile.id) {
                    entry.apply_to_profile(profile);
                }
            }
        }

        Ok((settings, secret_store))
    }

    /// 仅解析并规范化 `preferences.json`（不落盘），返回 `(settings, needs_save)`。
    ///
    /// 仅当文件不存在、发生旧版/Schema 迁移、反序列化回退或规范化改写字段时 `needs_save` 为 `true`，
    /// 避免常规启动与重建重复触发无意义写盘与 `fsync`。
    fn parse_settings_file(path: &Path) -> Result<(AppSettings, bool), String> {
        if !path.exists() {
            return Ok((AppSettings::default(), true));
        }

        let raw = std::fs::read_to_string(path).map_err(|e| {
            tracing::warn!(
                target: "session",
                error = %e,
                path = %path.display(),
                "failed to read the settings file"
            );
            format!("failed to read the settings file: {e}")
        })?;
        let parsed: serde_json::Value = serde_json::from_str(&raw).map_err(|e| {
            tracing::warn!(
                target: "session",
                error = %e,
                path = %path.display(),
                "settings file contains invalid JSON"
            );
            format!("invalid JSON in the settings file: {e}")
        })?;

        // 检测是否为旧版平铺格式（根节点存在 nickname/servers/theme/pttHotkey/hotkeys 等且无 ui 对象）
        let is_legacy = parsed.is_object()
            && (parsed.get("ui").is_none()
                && (parsed.get("nickname").is_some()
                    || parsed.get("theme").is_some()
                    || parsed.get("servers").is_some()
                    || parsed.get("pttHotkey").is_some()
                    || parsed.get("hotkeys").is_some()));

        if is_legacy {
            tracing::info!(
                target: "session",
                path = %path.display(),
                "legacy flat settings file migrated to the nested schema"
            );
        }
        let mut deserialization_fallback = false;
        let mut settings: AppSettings = if is_legacy {
            let mut migrated = AppSettings::default();
            if let Some(serde_json::Value::Array(servers)) = parsed.get("servers") {
                migrated.network.servers =
                    serde_json::from_value(serde_json::Value::Array(servers.clone()))
                        .unwrap_or_default();
            }
            if let Some(val) = parsed.get("nickname").and_then(|v| v.as_str()) {
                migrated.ui.nickname = val.to_string();
            }
            if let Some(val) = parsed.get("theme").and_then(|v| v.as_str()) {
                migrated.ui.theme = val.to_string();
            }
            if let Some(val) = parsed.get("motion").and_then(|v| v.as_str()) {
                migrated.ui.motion = val.to_string();
            }
            if let Some(hotkeys) = parsed.get("hotkeys") {
                migrated.ui.hotkeys = UiSettings::parse_hotkeys_value(hotkeys);
            }
            if let Some(val) = parsed
                .get("pttHotkey")
                .and_then(|v| v.as_i64())
                .filter(|&id| id > 0)
            {
                migrated.ui.ptt_hotkey = Some(val);
            }
            if let Some(val) = parsed.get("channelPanelWidth").and_then(|v| v.as_f64()) {
                migrated.ui.channel_panel_width = Some(val);
            }
            if let Some(val) = parsed.get("voiceMeterSource").and_then(|v| v.as_str()) {
                migrated.ui.voice_meter_source = val.to_string();
            }
            if let Some(val) = parsed.get("locale").and_then(|v| v.as_str()) {
                migrated.ui.locale = Some(val.to_string());
            }
            if let Some(map) = parsed.get("lastConnected") {
                migrated.ui.last_connected =
                    serde_json::from_value(map.clone()).unwrap_or_default();
            }
            if let Some(map) = parsed.get("serverIcons") {
                migrated.ui.server_icons = serde_json::from_value(map.clone()).unwrap_or_default();
            }
            if let Some(map) = parsed.get("collapsedChannels") {
                migrated.ui.collapsed_channels = UiSettings::parse_collapsed_channels_value(map);
            }
            if let Some(val) = parsed.get("closeToTray").and_then(|v| v.as_bool()) {
                migrated.ui.close_to_tray = val;
            }
            if let Some(val) = parsed
                .get("showServerQueryClients")
                .and_then(|v| v.as_bool())
            {
                migrated.ui.show_server_query_clients = val;
            }
            if let Some(audio) = parsed.get("audio")
                && let Ok(audio_settings) = serde_json::from_value::<AudioSettings>(audio.clone())
            {
                migrated.audio = audio_settings;
            } else if let Some(noise_suppression) =
                parsed.get("noiseSuppression").and_then(|v| v.as_bool())
            {
                migrated.audio.noise_suppression = noise_suppression;
            }
            migrated.schema_version = 4;
            migrated
        } else {
            serde_json::from_value(parsed).unwrap_or_else(|err| {
                deserialization_fallback = true;
                tracing::warn!(
                    target: "session",
                    error = %err,
                    path = %path.display(),
                    "settings file does not match the expected schema; falling back to defaults"
                );
                AppSettings::default()
            })
        };

        let mut dirty = is_legacy || deserialization_fallback;

        // 规范化 UI 与音频设置（例如空昵称自动回退为默认昵称，对齐热键与遗留 pttHotkey，清洗设备增益表与成员音频/提示音配置）
        dirty |= settings.ui.normalize_nickname();
        dirty |= settings.ui.normalize_hotkeys();
        dirty |= settings.ui.normalize_collapsed_channels();
        dirty |= settings.audio.normalize_mic_gains();
        dirty |= settings.audio.normalize_member_audio();
        dirty |= settings.audio.normalize_sound_cues();

        // 统一保持最新的 schema 版本并迁移存量配置
        if settings.schema_version < 5 {
            for value in settings.ui.server_icons.values_mut() {
                if value == "community" {
                    *value = "auto".to_string();
                }
            }
            settings.schema_version = 5;
            dirty = true;
        }
        if settings.schema_version < 6 {
            settings.schema_version = 6;
            dirty = true;
        }

        Ok((settings, dirty))
    }

    /// 从磁盘读取设置；若为旧版平铺格式或缺少字段，自动迁移并原子写回。
    #[cfg(test)]
    fn load_and_migrate(path: &Path) -> Result<AppSettings, String> {
        let (settings, _) = Self::parse_settings_file(path)?;
        Self::save_atomic(path, &settings)?;
        Ok(settings)
    }

    /// 原子写入磁盘：始终剥离服务器敏感凭据，按 Unix `0600` 写入临时文件 + fsync + rename 覆盖。
    fn save_atomic(path: &Path, settings: &AppSettings) -> Result<(), String> {
        let mut sanitized = settings.clone();
        for profile in &mut sanitized.network.servers {
            *profile = profile.stripped_secrets();
        }
        let serialized = serde_json::to_vec_pretty(&sanitized).map_err(|e| {
            tracing::warn!(
                target: "session",
                error = %e,
                "failed to serialize settings"
            );
            format!("failed to serialize settings: {e}")
        })?;
        write_atomic_0600(path, &serialized).map_err(|e| {
            tracing::warn!(
                target: "session",
                error = %e,
                path = %path.display(),
                "failed to save settings file"
            );
            e.to_string()
        })
    }
}

fn extract_secrets_map(profiles: &[ServerProfile]) -> BTreeMap<String, ServerSecrets> {
    let mut map = BTreeMap::new();
    for profile in profiles {
        let entry = ServerSecrets::from_profile(profile);
        if !entry.is_empty() {
            map.insert(profile.id.clone(), entry);
        }
    }
    map
}

#[cfg(test)]
pub(crate) static TEST_SETTINGS_LOCK: tokio::sync::Mutex<()> = tokio::sync::Mutex::const_new(());

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn legacy_flat_json_migrates_seamlessly_and_retains_data() {
        let dir =
            std::env::temp_dir().join(format!("flspeak-settings-test-{:x}", rand::random::<u64>()));
        let path = dir.join("settings.json");
        let _ = std::fs::create_dir_all(&dir);

        let legacy_json = r#"{
            "schema": 3,
            "nickname": "TestUser",
            "theme": "dark",
            "motion": "off",
            "pttHotkey": 42,
            "servers": [
                {
                    "id": "ts.example.com:9987",
                    "label": "Example Server",
                    "host": "ts.example.com",
                    "port": 9987,
                    "server_password": null,
                    "default_channel": null,
                    "default_channel_password": null
                }
            ]
        }"#;
        std::fs::write(&path, legacy_json).unwrap();

        let settings = SettingsManager::load_and_migrate(&path).unwrap();
        assert_eq!(settings.schema_version, 6);
        assert_eq!(settings.ui.nickname, "TestUser");
        assert_eq!(settings.ui.theme, "dark");
        assert_eq!(settings.ui.motion, "off");
        assert_eq!(settings.ui.ptt_hotkey, Some(42));
        assert_eq!(
            settings.ui.hotkeys.get("pushToTalk"),
            Some(&crate::settings::schema::HotkeyBinding {
                key_id: 42,
                modifiers: 0
            })
        );
        assert_eq!(settings.network.servers.len(), 1);
        assert_eq!(settings.network.servers[0].label, "Example Server");

        // 验证写回的文件已经为嵌套结构
        let raw = std::fs::read_to_string(&path).unwrap();
        let value: serde_json::Value = serde_json::from_str(&raw).unwrap();
        assert!(value.get("ui").is_some());
        assert!(value.get("network").is_some());
        assert_eq!(value["ui"]["nickname"], "TestUser");
        assert_eq!(value["ui"]["hotkeys"]["pushToTalk"]["keyId"], 42);
        assert_eq!(value["ui"]["hotkeys"]["pushToTalk"]["modifiers"], 0);

        // 验证前端 fallback 写入的 audio.noiseSuppression = false 在迁移时不会丢失
        let fallback_json = r#"{
            "nickname": "FallbackUser",
            "noiseSuppression": false,
            "audio": { "noiseSuppression": false }
        }"#;
        std::fs::write(&path, fallback_json).unwrap();
        let migrated = SettingsManager::load_and_migrate(&path).unwrap();
        assert!(!migrated.audio.noise_suppression);

        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn atomic_save_leaves_no_temporary_file() {
        let dir =
            std::env::temp_dir().join(format!("flspeak-settings-save-{:x}", rand::random::<u64>()));
        let path = dir.join("settings.json");
        let _ = std::fs::create_dir_all(&dir);

        let mut settings = AppSettings::default();
        settings.ui.nickname = "AtomicUser".to_string();
        SettingsManager::save_atomic(&path, &settings).unwrap();

        assert!(path.exists());
        let read_back = SettingsManager::load_and_migrate(&path).unwrap();
        assert_eq!(read_back.ui.nickname, "AtomicUser");

        // 检查没有留下 tmp 文件
        let entries = std::fs::read_dir(&dir).unwrap();
        let count = entries.filter_map(Result::ok).count();
        assert_eq!(count, 1);

        let _ = std::fs::remove_dir_all(&dir);
    }

    #[tokio::test]
    async fn update_ui_preserves_servers_and_network_state() {
        use crate::settings::secrets::{InMemoryKeychain, KeychainProvider};
        use std::sync::Arc;

        let _guard = TEST_SETTINGS_LOCK.lock().await;
        let dir =
            std::env::temp_dir().join(format!("flspeak-settings-ui-{:x}", rand::random::<u64>()));
        let path = dir.join("preferences.json");
        std::fs::create_dir_all(&dir).unwrap();

        let mut initial = AppSettings::default();
        initial.network.servers.push(server::ServerProfile {
            id: "ts.example.com:9987".into(),
            label: "Home".into(),
            host: "ts.example.com".into(),
            port: 9987,
            ..server::ServerProfile::default()
        });
        SettingsManager::save_atomic(&path, &initial).unwrap();

        let keychain = Arc::new(InMemoryKeychain::default());
        SettingsManager::init_with_driver(
            path.clone(),
            SecretDriver::Keychain {
                provider: keychain as Arc<dyn KeychainProvider>,
                cached_key: None,
            },
        )
        .unwrap();
        SettingsManager::update_ui(|ui| ui.nickname = "NewNickname".into()).unwrap();

        let in_memory = SettingsManager::get().unwrap();
        assert_eq!(in_memory.ui.nickname, "NewNickname");
        assert_eq!(in_memory.network.servers.len(), 1);
        assert_eq!(in_memory.network.servers[0].id, "ts.example.com:9987");

        let public_json: serde_json::Value =
            serde_json::from_str(&SettingsManager::get_json().unwrap()).unwrap();
        assert_eq!(public_json["ui"]["nickname"], "NewNickname");
        assert!(public_json.get("network").is_none());

        let reloaded = SettingsManager::load_and_migrate(&path).unwrap();
        assert_eq!(reloaded.ui.nickname, "NewNickname");
        assert_eq!(reloaded.network.servers.len(), 1);
        assert_eq!(reloaded.network.servers[0].id, "ts.example.com:9987");

        let _ = std::fs::remove_dir_all(&dir);
    }

    #[tokio::test]
    async fn nickname_normalization_and_fallback() {
        use crate::settings::secrets::{InMemoryKeychain, KeychainProvider};
        use std::sync::Arc;

        let _guard = TEST_SETTINGS_LOCK.lock().await;
        let dir =
            std::env::temp_dir().join(format!("flspeak-settings-nick-{:x}", rand::random::<u64>()));
        let path = dir.join("preferences.json");
        std::fs::create_dir_all(&dir).unwrap();
        SettingsManager::save_atomic(&path, &AppSettings::default()).unwrap();

        let keychain = Arc::new(InMemoryKeychain::default());
        SettingsManager::init_with_driver(
            path.clone(),
            SecretDriver::Keychain {
                provider: keychain as Arc<dyn KeychainProvider>,
                cached_key: None,
            },
        )
        .unwrap();

        // 1. 测试 update_ui 闭包内设为空白，出口处自动规范化为默认昵称。
        SettingsManager::update_ui(|ui| ui.nickname = "   ".into()).unwrap();
        assert_eq!(
            SettingsManager::get().unwrap().ui.nickname,
            UiSettings::DEFAULT_NICKNAME
        );
        assert_eq!(
            SettingsManager::load_and_migrate(&path)
                .unwrap()
                .ui
                .nickname,
            "FlSpeakUser"
        );

        // 2. 测试经 update_ui_from_json 提交带前后空白的昵称自动 trim 并落盘。
        SettingsManager::update_ui_from_json(r#"{"nickname":"  Bob  "}"#).unwrap();
        assert_eq!(SettingsManager::get().unwrap().ui.nickname, "Bob");
        assert_eq!(
            SettingsManager::load_and_migrate(&path)
                .unwrap()
                .ui
                .nickname,
            "Bob"
        );

        // 3. 测试 load_and_migrate 加载空昵称时回退。
        let empty_nick_json = r#"{
            "schemaVersion": 4,
            "network": { "servers": [] },
            "audio": { "vadThreshold": 0.015, "vadHangoverFrames": 15, "pttMode": false, "inputDeviceId": null, "outputDeviceId": null },
            "ui": { "nickname": "" }
        }"#;
        std::fs::write(&path, empty_nick_json).unwrap();
        let loaded = SettingsManager::load_and_migrate(&path).unwrap();
        assert_eq!(loaded.ui.nickname, UiSettings::DEFAULT_NICKNAME);

        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn v4_server_icons_migrate_default_community_to_auto_once() {
        let dir = std::env::temp_dir().join(format!(
            "flspeak-settings-icons-{:x}",
            rand::random::<u64>()
        ));
        let path = dir.join("settings.json");
        let _ = std::fs::create_dir_all(&dir);

        let v4_json = r#"{
            "schemaVersion": 4,
            "network": { "servers": [] },
            "audio": { "vadThreshold": 0.015, "vadHangoverFrames": 15, "pttMode": false, "inputDeviceId": null, "outputDeviceId": null },
            "ui": {
                "nickname": "User",
                "serverIcons": {
                    "a:9987": "community",
                    "b:9987": "gaming"
                }
            }
        }"#;
        std::fs::write(&path, v4_json).unwrap();
        let migrated = SettingsManager::load_and_migrate(&path).unwrap();
        assert_eq!(migrated.schema_version, 6);
        assert_eq!(
            migrated.ui.server_icons.get("a:9987").map(String::as_str),
            Some("auto")
        );
        assert_eq!(
            migrated.ui.server_icons.get("b:9987").map(String::as_str),
            Some("gaming")
        );

        // v5 之后用户主动选回 "community" 时必须保留。
        let v5_json = r#"{
            "schemaVersion": 5,
            "network": { "servers": [] },
            "audio": { "vadThreshold": 0.015, "vadHangoverFrames": 15, "pttMode": false, "inputDeviceId": null, "outputDeviceId": null },
            "ui": {
                "nickname": "User",
                "serverIcons": {
                    "a:9987": "community"
                }
            }
        }"#;
        std::fs::write(&path, v5_json).unwrap();
        let reloaded = SettingsManager::load_and_migrate(&path).unwrap();
        assert_eq!(reloaded.schema_version, 6);
        assert_eq!(
            reloaded.ui.server_icons.get("a:9987").map(String::as_str),
            Some("community")
        );
        assert!(reloaded.audio.member_audio.is_empty());
        assert!(reloaded.audio.sound_cues.enabled);
        assert_eq!(reloaded.audio.sound_cues.volume_percent, 100);

        // Verify update_audio_from_json preserves Actor-managed member_audio and sound_cues.
        let init_dir = std::env::temp_dir().join(format!(
            "flspeak-audio-preserve-{:x}",
            rand::random::<u64>()
        ));
        let _ = std::fs::create_dir_all(&init_dir);
        let init_path = init_dir.join("preferences.json");
        let _lock = TEST_SETTINGS_LOCK.blocking_lock();
        let keychain = std::sync::Arc::new(crate::settings::secrets::InMemoryKeychain::default());
        SettingsManager::init_with_driver(
            init_path,
            SecretDriver::Keychain {
                provider: keychain as std::sync::Arc<dyn crate::settings::KeychainProvider>,
                cached_key: None,
            },
        )
        .unwrap();
        SettingsManager::update_member_audio(vec![crate::settings::schema::MemberAudioOverride {
            uid: "alice".into(),
            volume_offset_percent: -35,
            muted: true,
        }])
        .unwrap();
        let mut custom_cues = crate::settings::schema::SoundCuesSettings {
            enabled: false,
            volume_percent: 45,
            ..Default::default()
        };
        custom_cues
            .custom_files
            .insert("poke".into(), "poke.wav".into());
        SettingsManager::update_sound_cues(custom_cues.clone()).unwrap();
        SettingsManager::update_audio_from_json(r#"{"vadThreshold":0.04,"vadHangoverFrames":12}"#)
            .unwrap();
        let after = SettingsManager::get().unwrap();
        assert_eq!(after.audio.vad_threshold, 0.04);
        assert_eq!(after.audio.member_audio.len(), 1);
        assert_eq!(after.audio.member_audio[0].uid, "alice");
        assert_eq!(after.audio.member_audio[0].volume_offset_percent, -35);
        assert!(after.audio.member_audio[0].muted);
        assert_eq!(after.audio.sound_cues, custom_cues);

        let _ = std::fs::remove_dir_all(&init_dir);
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn subscribe_audio_notifies_and_prunes_disconnected_listeners() {
        let seen = std::sync::Arc::new(std::sync::Mutex::new(Vec::new()));
        let active = std::sync::Arc::new(std::sync::atomic::AtomicBool::new(true));

        let seen_cb = std::sync::Arc::clone(&seen);
        let active_cb = std::sync::Arc::clone(&active);
        SettingsManager::subscribe_audio(move |audio| {
            if !active_cb.load(std::sync::atomic::Ordering::Relaxed) {
                return false;
            }
            seen_cb
                .lock()
                .unwrap()
                .push((audio.vad_threshold, audio.vad_hangover_frames));
            true
        });

        let first = AudioSettings {
            vad_threshold: 0.032,
            vad_hangover_frames: 9,
            ..AudioSettings::default()
        };
        SettingsManager::notify_audio_listeners(&first);
        assert_eq!(seen.lock().unwrap().as_slice(), &[(0.032, 9)]);

        active.store(false, std::sync::atomic::Ordering::Relaxed);
        let second = AudioSettings {
            vad_threshold: 0.055,
            vad_hangover_frames: 4,
            ..AudioSettings::default()
        };
        SettingsManager::notify_audio_listeners(&second);
        assert_eq!(seen.lock().unwrap().len(), 1);
    }

    #[test]
    fn update_audio_from_json_preserves_actor_managed_device_ids() {
        let _guard = TEST_SETTINGS_LOCK.blocking_lock();
        let dir = std::env::temp_dir().join(format!(
            "flspeak-settings-audio-{:x}",
            rand::random::<u64>()
        ));
        let path = dir.join("preferences.json");
        let _ = std::fs::create_dir_all(&dir);

        SettingsManager::init(path.clone()).unwrap();
        SettingsManager::update_audio_devices(Some("mic-1".into()), Some("out-1".into())).unwrap();
        SettingsManager::update_audio_from_json(
            r#"{"noiseSuppression":false,"inputDeviceId":"clobber","outputDeviceId":null}"#,
        )
        .unwrap();

        let (ns, input, output) = SettingsManager::with(|s| {
            (
                s.audio.noise_suppression,
                s.audio.input_device_id.clone(),
                s.audio.output_device_id.clone(),
            )
        })
        .unwrap();
        assert!(!ns);
        assert_eq!(input.as_deref(), Some("mic-1"));
        assert_eq!(output.as_deref(), Some("out-1"));

        let reloaded = SettingsManager::load_and_migrate(&path).unwrap();
        assert!(!reloaded.audio.noise_suppression);
        assert_eq!(reloaded.audio.input_device_id.as_deref(), Some("mic-1"));
        assert_eq!(reloaded.audio.output_device_id.as_deref(), Some("out-1"));

        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn legacy_flat_json_with_hotkeys_preserves_bindings_on_migration() {
        use crate::settings::schema::HotkeyBinding;

        let dir = std::env::temp_dir().join(format!(
            "flspeak-settings-hotkeys-flat-{:x}",
            rand::random::<u64>()
        ));
        let path = dir.join("preferences.json");
        let _ = std::fs::create_dir_all(&dir);

        let fallback_json = r#"{
            "nickname": "HotkeyUser",
            "hotkeys": {
                "toggleMic": {"keyId": 109, "modifiers": 3},
                "toggleAway": {"keyId": 97, "modifiers": 8}
            },
            "pttHotkey": null
        }"#;
        std::fs::write(&path, fallback_json).unwrap();

        let migrated = SettingsManager::load_and_migrate(&path).unwrap();
        assert_eq!(migrated.ui.nickname, "HotkeyUser");
        assert_eq!(migrated.ui.ptt_hotkey, None);
        assert_eq!(
            migrated.ui.hotkeys.get("toggleMic"),
            Some(&HotkeyBinding {
                key_id: 109,
                modifiers: 3
            })
        );
        assert_eq!(
            migrated.ui.hotkeys.get("toggleAway"),
            Some(&HotkeyBinding {
                key_id: 97,
                modifiers: 8
            })
        );
        assert!(!migrated.ui.hotkeys.contains_key("pushToTalk"));

        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn nested_v5_json_backfills_ptt_hotkey_and_preserves_servers_on_malformed_hotkeys() {
        use crate::settings::schema::HotkeyBinding;

        let dir = std::env::temp_dir().join(format!(
            "flspeak-settings-hotkeys-v5-{:x}",
            rand::random::<u64>()
        ));
        let path = dir.join("preferences.json");
        let _ = std::fs::create_dir_all(&dir);

        let v5_json = r#"{
            "schemaVersion": 5,
            "network": {
                "servers": [
                    {
                        "id": "ts.example.com:9987",
                        "label": "KeepServer",
                        "host": "ts.example.com",
                        "port": 9987,
                        "server_password": null,
                        "default_channel": null,
                        "default_channel_password": null
                    }
                ]
            },
            "audio": { "vadThreshold": 0.015, "vadHangoverFrames": 15, "pttMode": false, "noiseSuppression": true, "inputDeviceId": null, "outputDeviceId": null },
            "ui": {
                "nickname": "User",
                "pttHotkey": 77,
                "hotkeys": {
                    "toggleMic": {"keyId": 109, "modifiers": 1},
                    "corrupted": {"keyId": "bad", "modifiers": -2}
                }
            }
        }"#;
        std::fs::write(&path, v5_json).unwrap();

        let migrated = SettingsManager::load_and_migrate(&path).unwrap();
        assert_eq!(migrated.network.servers.len(), 1);
        assert_eq!(migrated.network.servers[0].label, "KeepServer");
        assert_eq!(migrated.ui.ptt_hotkey, Some(77));
        assert_eq!(
            migrated.ui.hotkeys.get("pushToTalk"),
            Some(&HotkeyBinding {
                key_id: 77,
                modifiers: 0
            })
        );
        assert_eq!(
            migrated.ui.hotkeys.get("toggleMic"),
            Some(&HotkeyBinding {
                key_id: 109,
                modifiers: 1
            })
        );
        assert!(!migrated.ui.hotkeys.contains_key("corrupted"));

        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn update_ui_from_json_and_get_json_round_trip_syncs_all_actions_and_clears_ptt() {
        use crate::settings::schema::HotkeyBinding;

        let _guard = TEST_SETTINGS_LOCK.blocking_lock();
        let dir = std::env::temp_dir().join(format!(
            "flspeak-settings-hotkeys-rt-{:x}",
            rand::random::<u64>()
        ));
        let path = dir.join("preferences.json");
        let _ = std::fs::create_dir_all(&dir);

        std::fs::write(
            &path,
            r#"{"schemaVersion":5,"ui":{"nickname":"Alice","pttHotkey":42}}"#,
        )
        .unwrap();

        SettingsManager::init(path.clone()).unwrap();
        let initial_json: serde_json::Value =
            serde_json::from_str(&SettingsManager::get_json().unwrap()).unwrap();
        assert_eq!(initial_json["ui"]["pttHotkey"], 42);
        assert_eq!(initial_json["ui"]["hotkeys"]["pushToTalk"]["keyId"], 42);
        assert_eq!(initial_json["ui"]["hotkeys"]["pushToTalk"]["modifiers"], 0);

        SettingsManager::update_ui_from_json(
            r#"{
                "nickname": "Alice",
                "hotkeys": {
                    "toggleMic": {"keyId": 109, "modifiers": 3},
                    "toggleSpeaker": {"keyId": 100, "modifiers": 4},
                    "pushToTalk": {"keyId": 99, "modifiers": 0},
                    "toggleAway": {"keyId": 97, "modifiers": 8},
                    "toggleVoiceMode": {"keyId": 118, "modifiers": 1}
                },
                "pttHotkey": 42
            }"#,
        )
        .unwrap();

        let updated = SettingsManager::get().unwrap();
        assert_eq!(updated.ui.hotkeys.len(), 5);
        assert_eq!(updated.ui.ptt_hotkey, Some(99));
        assert_eq!(
            updated.ui.hotkeys.get("toggleVoiceMode"),
            Some(&HotkeyBinding {
                key_id: 118,
                modifiers: 1
            })
        );

        let updated_json: serde_json::Value =
            serde_json::from_str(&SettingsManager::get_json().unwrap()).unwrap();
        assert_eq!(updated_json["ui"]["pttHotkey"], 99);
        assert_eq!(updated_json["ui"]["hotkeys"]["toggleMic"]["modifiers"], 3);

        SettingsManager::update_ui_from_json(
            r#"{
                "nickname": "Alice",
                "hotkeys": {
                    "toggleMic": {"keyId": 109, "modifiers": 3}
                },
                "pttHotkey": null
            }"#,
        )
        .unwrap();

        let cleared = SettingsManager::get().unwrap();
        assert_eq!(cleared.ui.ptt_hotkey, None);
        assert!(!cleared.ui.hotkeys.contains_key("pushToTalk"));
        assert_eq!(cleared.ui.hotkeys.len(), 1);

        let reloaded = SettingsManager::load_and_migrate(&path).unwrap();
        assert_eq!(reloaded.ui.ptt_hotkey, None);
        assert!(!reloaded.ui.hotkeys.contains_key("pushToTalk"));

        SettingsManager::update_ui_from_json(r#"{"nickname":"Alice","pttHotkey":77}"#).unwrap();
        let legacy_updated = SettingsManager::get().unwrap();
        assert_eq!(legacy_updated.ui.ptt_hotkey, Some(77));
        assert_eq!(
            legacy_updated.ui.hotkeys.get("pushToTalk"),
            Some(&HotkeyBinding {
                key_id: 77,
                modifiers: 0
            })
        );

        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn nested_v5_json_with_malformed_ptt_hotkey_preserves_servers_and_sanitizes_hotkeys() {
        use crate::settings::schema::HotkeyBinding;

        let dir = std::env::temp_dir().join(format!(
            "flspeak-settings-bad-ptt-v5-{:x}",
            rand::random::<u64>()
        ));
        let path = dir.join("preferences.json");
        let _ = std::fs::create_dir_all(&dir);

        let bad_ptt_v5 = r#"{
            "schemaVersion": 5,
            "network": {
                "servers": [
                    {
                        "id": "ts.example.com:9987",
                        "label": "KeepServer",
                        "host": "ts.example.com",
                        "port": 9987,
                        "server_password": null,
                        "default_channel": null,
                        "default_channel_password": null
                    }
                ]
            },
            "audio": { "vadThreshold": 0.015, "vadHangoverFrames": 15, "pttMode": false, "noiseSuppression": true, "inputDeviceId": null, "outputDeviceId": null },
            "ui": {
                "nickname": "KeepNick",
                "pttHotkey": "not-an-int",
                "hotkeys": {
                    "toggleMic": {"keyId": 77, "modifiers": 17}
                }
            }
        }"#;
        std::fs::write(&path, bad_ptt_v5).unwrap();

        let loaded = SettingsManager::load_and_migrate(&path).unwrap();
        assert_eq!(loaded.network.servers.len(), 1);
        assert_eq!(loaded.network.servers[0].label, "KeepServer");
        assert_eq!(loaded.ui.nickname, "KeepNick");
        assert_eq!(loaded.ui.ptt_hotkey, None);
        assert_eq!(
            loaded.ui.hotkeys.get("toggleMic"),
            Some(&HotkeyBinding {
                key_id: 77,
                modifiers: 1
            })
        );

        let normalized_ptt_v5 = r#"{
            "schemaVersion": 5,
            "network": {
                "servers": [
                    {
                        "id": "ts.example.com:9987",
                        "label": "KeepServer",
                        "host": "ts.example.com",
                        "port": 9987,
                        "server_password": null,
                        "default_channel": null,
                        "default_channel_password": null
                    }
                ]
            },
            "ui": {
                "nickname": "KeepNick",
                "pttHotkey": 42,
                "hotkeys": {
                    "pushToTalk": {"keyId": 99, "modifiers": 5},
                    "toggleMic": {"keyId": 65, "modifiers": 17}
                }
            }
        }"#;
        std::fs::write(&path, normalized_ptt_v5).unwrap();

        let normalized = SettingsManager::load_and_migrate(&path).unwrap();
        assert_eq!(normalized.network.servers.len(), 1);
        assert_eq!(normalized.ui.ptt_hotkey, Some(99));
        assert_eq!(
            normalized.ui.hotkeys.get("pushToTalk"),
            Some(&HotkeyBinding {
                key_id: 99,
                modifiers: 0
            })
        );
        assert_eq!(
            normalized.ui.hotkeys.get("toggleMic"),
            Some(&HotkeyBinding {
                key_id: 65,
                modifiers: 1
            })
        );

        let _ = std::fs::remove_dir_all(&dir);
    }

    #[tokio::test]
    async fn update_ui_from_json_and_get_json_round_trip_close_to_tray() {
        let _guard = TEST_SETTINGS_LOCK.lock().await;
        let dir = std::env::temp_dir().join(format!(
            "flspeak-settings-close-to-tray-{:x}",
            rand::random::<u64>()
        ));
        let path = dir.join("preferences.json");
        let _ = std::fs::create_dir_all(&dir);

        // 旧配置缺少 closeToTray 时自动回填为 true。
        std::fs::write(&path, r#"{"schemaVersion":5,"ui":{"nickname":"TrayUser"}}"#).unwrap();
        SettingsManager::init(path.clone()).unwrap();
        let initial: serde_json::Value =
            serde_json::from_str(&SettingsManager::get_json().unwrap()).unwrap();
        assert_eq!(initial["ui"]["closeToTray"], true);

        SettingsManager::update_ui_from_json(r#"{"nickname":"TrayUser","closeToTray":false}"#)
            .unwrap();
        let after_disable: serde_json::Value =
            serde_json::from_str(&SettingsManager::get_json().unwrap()).unwrap();
        assert_eq!(after_disable["ui"]["closeToTray"], false);

        let persisted = SettingsManager::load_and_migrate(&path).unwrap();
        assert!(!persisted.ui.close_to_tray);

        SettingsManager::update_ui_from_json(r#"{"nickname":"TrayUser","closeToTray":true}"#)
            .unwrap();
        let after_enable: serde_json::Value =
            serde_json::from_str(&SettingsManager::get_json().unwrap()).unwrap();
        assert_eq!(after_enable["ui"]["closeToTray"], true);

        let _ = std::fs::remove_dir_all(&dir);
    }

    #[tokio::test]
    async fn update_preferences_from_json_skips_audio_notify_and_noop_disk_writes() {
        use std::sync::Arc;
        use std::sync::atomic::{AtomicUsize, Ordering};
        use std::time::{Duration, SystemTime};

        let _guard = TEST_SETTINGS_LOCK.lock().await;
        let dir = std::env::temp_dir().join(format!(
            "flspeak-settings-prefs-batch-{:x}",
            rand::random::<u64>()
        ));
        let path = dir.join("preferences.json");
        let _ = std::fs::create_dir_all(&dir);
        SettingsManager::init(path.clone()).unwrap();

        let audio_notifications = Arc::new(AtomicUsize::new(0));
        let active = Arc::new(std::sync::atomic::AtomicBool::new(true));
        let notif_clone = Arc::clone(&audio_notifications);
        let active_clone = Arc::clone(&active);
        SettingsManager::subscribe_audio(move |_| {
            if !active_clone.load(Ordering::Acquire) {
                return false;
            }
            notif_clone.fetch_add(1, Ordering::AcqRel);
            true
        });

        // 1. UI-only update writes once and never notifies audio listeners.
        let saved_ui = SettingsManager::update_preferences_from_json(
            r#"{"nickname":"  Alice  ","locale":"en"}"#,
            None,
        )
        .unwrap();
        let parsed: serde_json::Value = serde_json::from_str(&saved_ui).unwrap();
        assert_eq!(parsed["ui"]["nickname"], "Alice");
        assert_eq!(parsed["ui"]["locale"], "en");
        assert_eq!(parsed["audio"]["noiseSuppression"], true);
        assert_eq!(audio_notifications.load(Ordering::Acquire), 0);

        // 2. Identical no-op update skips rewriting the file on disk.
        let past = SystemTime::UNIX_EPOCH + Duration::from_secs(1_700_000_000);
        let file = std::fs::OpenOptions::new().write(true).open(&path).unwrap();
        file.set_modified(past).unwrap();
        drop(file);

        let _ = SettingsManager::update_preferences_from_json(
            r#"{"nickname":"Alice","locale":"en"}"#,
            None,
        )
        .unwrap();
        let mtime_after_noop = std::fs::metadata(&path).unwrap().modified().unwrap();
        assert_eq!(mtime_after_noop, past);
        assert_eq!(audio_notifications.load(Ordering::Acquire), 0);

        // 3. Combined UI + audio update saves atomically once and notifies audio listeners once.
        let saved_both = SettingsManager::update_preferences_from_json(
            r#"{"nickname":"Alice","locale":"en"}"#,
            Some(false),
        )
        .unwrap();
        let parsed_both: serde_json::Value = serde_json::from_str(&saved_both).unwrap();
        assert_eq!(parsed_both["audio"]["noiseSuppression"], false);
        assert_eq!(audio_notifications.load(Ordering::Acquire), 1);

        active.store(false, Ordering::Release);
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[tokio::test]
    async fn public_json_omits_network_and_legacy_secrets_migrate_before_scrubbing() {
        use crate::settings::secrets::{
            ENCRYPTED_SECRETS_FILE, InMemoryKeychain, KeychainProvider,
        };
        use std::sync::Arc;

        let _guard = TEST_SETTINGS_LOCK.lock().await;
        let dir = std::env::temp_dir().join(format!(
            "flspeak-settings-secrets-mig-{:x}",
            rand::random::<u64>()
        ));
        let path = dir.join("preferences.json");
        std::fs::create_dir_all(&dir).unwrap();

        let legacy_json = r#"{
            "schemaVersion": 5,
            "network": {
                "servers": [
                    {
                        "id": "ts.example.com:9987",
                        "label": "Clan",
                        "host": "ts.example.com",
                        "port": 9987,
                        "server_password": "plain-server-pw",
                        "default_channel": "Lobby",
                        "default_channel_password": "plain-channel-pw",
                        "privilege_key": "PLAIN-TOKEN"
                    }
                ]
            },
            "ui": { "nickname": "Alice" }
        }"#;
        std::fs::write(&path, legacy_json).unwrap();

        // 1. 钥匙串报错时迁移失败：必须原样保留旧 preferences.json，绝不提前擦除。
        let failing_kc = Arc::new(InMemoryKeychain::with_error("keychain locked"));
        SettingsManager::init_with_driver(
            path.clone(),
            SecretDriver::Keychain {
                provider: failing_kc as Arc<dyn KeychainProvider>,
                cached_key: None,
            },
        )
        .unwrap();
        assert!(SettingsManager::is_secrets_locked());
        let raw_after_fail = std::fs::read_to_string(&path).unwrap();
        assert!(raw_after_fail.contains("plain-server-pw"));
        assert!(!dir.join(ENCRYPTED_SECRETS_FILE).exists());

        // 2. 钥匙串可用后启动：先原子写入并校验 secrets.enc，再擦除 preferences.json 中的明文。
        let good_kc = Arc::new(InMemoryKeychain::default());
        SettingsManager::init_with_driver(
            path.clone(),
            SecretDriver::Keychain {
                provider: Arc::clone(&good_kc) as Arc<dyn KeychainProvider>,
                cached_key: None,
            },
        )
        .unwrap();
        assert!(!SettingsManager::is_secrets_locked());
        assert!(dir.join(ENCRYPTED_SECRETS_FILE).exists());

        let raw_after_ok = std::fs::read_to_string(&path).unwrap();
        assert!(!raw_after_ok.contains("plain-server-pw"));
        assert!(!raw_after_ok.contains("plain-channel-pw"));
        assert!(!raw_after_ok.contains("PLAIN-TOKEN"));
        assert!(raw_after_ok.contains("Lobby"));

        // FFI 公共 JSON 严禁包含 network 或凭据。
        let public_json = SettingsManager::get_json().unwrap();
        let parsed_pub: serde_json::Value = serde_json::from_str(&public_json).unwrap();
        assert!(parsed_pub.get("network").is_none());
        assert!(!public_json.contains("plain-server-pw"));

        // 内存档案完整水合了迁移后的凭据。
        let servers = SettingsManager::with(|s| s.network.servers.clone()).unwrap();
        assert_eq!(servers.len(), 1);
        assert_eq!(
            servers[0].server_password.as_deref(),
            Some("plain-server-pw")
        );
        assert_eq!(
            servers[0].default_channel_password.as_deref(),
            Some("plain-channel-pw")
        );
        assert_eq!(servers[0].privilege_key.as_deref(), Some("PLAIN-TOKEN"));

        // 3. 模拟损坏/更换钥匙串后进入 Locked：阻止写新密码但允许非敏感改名，reset 后归档 .bak 并恢复写入。
        let wrong_kc = Arc::new(InMemoryKeychain::default());
        SettingsManager::init_with_driver(
            path.clone(),
            SecretDriver::Keychain {
                provider: wrong_kc as Arc<dyn KeychainProvider>,
                cached_key: None,
            },
        )
        .unwrap();
        assert!(SettingsManager::is_secrets_locked());

        let mut with_new_secret = SettingsManager::with(|s| s.network.servers.clone()).unwrap();
        with_new_secret[0].server_password = Some("cannot-write-while-locked".into());
        assert!(matches!(
            SettingsManager::save_servers(with_new_secret, true),
            Err(SecretStoreError::Locked(_))
        ));

        let mut rename_only = SettingsManager::with(|s| s.network.servers.clone()).unwrap();
        rename_only[0].label = "Renamed While Locked".into();
        SettingsManager::save_servers(rename_only, false).unwrap();

        let reset_servers = SettingsManager::reset_secret_store().unwrap();
        assert!(!SettingsManager::is_secrets_locked());
        assert!(dir.join("secrets.enc.bak").exists());
        assert!(!reset_servers[0].has_any_secret());

        let mut saved_after_reset = reset_servers;
        saved_after_reset[0].server_password = Some("fresh-secret".into());
        SettingsManager::save_servers(saved_after_reset, true).unwrap();
        assert_eq!(
            SettingsManager::with(|s| s.network.servers[0].server_password.clone()).unwrap(),
            Some("fresh-secret".into())
        );

        let _ = std::fs::remove_dir_all(&dir);
    }

    #[tokio::test]
    async fn image_upload_settings_split_public_and_secret_storage_and_respect_lock() {
        use crate::settings::schema::{ImageUploadMode, ResolvedImageUploadSettings};
        use crate::settings::secrets::{InMemoryKeychain, KeychainProvider};
        use std::sync::Arc;

        let _guard = TEST_SETTINGS_LOCK.lock().await;
        let dir = std::env::temp_dir().join(format!(
            "flspeak-settings-image-upload-{:x}",
            rand::random::<u64>()
        ));
        let path = dir.join("preferences.json");
        std::fs::create_dir_all(&dir).unwrap();

        let kc = Arc::new(InMemoryKeychain::default());
        SettingsManager::init_with_driver(
            path.clone(),
            SecretDriver::Keychain {
                provider: Arc::clone(&kc) as Arc<dyn KeychainProvider>,
                cached_key: None,
            },
        )
        .unwrap();

        // Save both cloud CDK and HTTP PUT config + token.
        let saved = SettingsManager::save_image_upload_settings(ResolvedImageUploadSettings {
            mode: ImageUploadMode::CustomHttpPut,
            mode_explicit: true,
            http_put_upload_base: Some("  https://upload.example.com/  ".into()),
            http_put_public_base: Some("  https://images.example.com/  ".into()),
            http_put_token: Some("  super-secret-token  ".into()),
            cloud_cdk: Some("  FLS-SECRET-CODE  ".into()),
        })
        .unwrap();
        assert_eq!(
            saved.http_put_upload_base.as_deref(),
            Some("https://upload.example.com/")
        );
        assert_eq!(
            saved.http_put_public_base.as_deref(),
            Some("https://images.example.com/")
        );
        assert_eq!(saved.http_put_token.as_deref(), Some("super-secret-token"));
        assert_eq!(saved.cloud_cdk.as_deref(), Some("FLS-SECRET-CODE"));

        // Non-sensitive fields live in preferences.json; secrets MUST NOT appear there or in get_json().
        let prefs_raw = std::fs::read_to_string(&path).unwrap();
        assert!(prefs_raw.contains("customHttpPut"));
        assert!(prefs_raw.contains("https://upload.example.com/"));
        assert!(!prefs_raw.contains("super-secret-token"));
        assert!(!prefs_raw.contains("FLS-SECRET-CODE"));
        assert!(!prefs_raw.contains("httpPutToken"));
        assert!(!prefs_raw.contains("cloudCdk"));

        let public_json = SettingsManager::get_json().unwrap();
        assert!(!public_json.contains("super-secret-token"));
        assert!(!public_json.contains("FLS-SECRET-CODE"));
        assert!(!public_json.contains("imageUpload"));

        // Reloading rehydrates both non-sensitive fields and secrets.
        SettingsManager::init_with_driver(
            path.clone(),
            SecretDriver::Keychain {
                provider: Arc::clone(&kc) as Arc<dyn KeychainProvider>,
                cached_key: None,
            },
        )
        .unwrap();
        let reloaded = SettingsManager::get_image_upload_settings().unwrap();
        assert_eq!(reloaded, saved);

        // Saving servers preserves image upload secrets.
        let mut servers = SettingsManager::with(|s| s.network.servers.clone()).unwrap();
        servers.push(server::ServerProfile {
            id: "s1".into(),
            label: "Home".into(),
            host: "ts.example.com".into(),
            port: 9987,
            server_password: Some("srv-pw".into()),
            ..server::ServerProfile::default()
        });
        SettingsManager::save_servers(servers, true).unwrap();
        assert_eq!(
            SettingsManager::get_image_upload_settings()
                .unwrap()
                .cloud_cdk
                .as_deref(),
            Some("FLS-SECRET-CODE")
        );

        // Clearing HTTP PUT bases also clears the HTTP PUT token while keeping cloud CDK.
        let cleared_http =
            SettingsManager::save_image_upload_settings(ResolvedImageUploadSettings {
                mode: ImageUploadMode::FlspeakCloud,
                mode_explicit: true,
                http_put_upload_base: None,
                http_put_public_base: None,
                http_put_token: Some("ignored-orphan-token".into()),
                cloud_cdk: Some("FLS-SECRET-CODE".into()),
            })
            .unwrap();
        assert!(cleared_http.http_put_token.is_none());
        assert_eq!(cleared_http.cloud_cdk.as_deref(), Some("FLS-SECRET-CODE"));

        // Lock store by switching keychain: secret mutation fails with Locked; mode-only switch succeeds.
        let wrong_kc = Arc::new(InMemoryKeychain::default());
        SettingsManager::init_with_driver(
            path.clone(),
            SecretDriver::Keychain {
                provider: wrong_kc,
                cached_key: None,
            },
        )
        .unwrap();
        assert!(SettingsManager::is_secrets_locked());

        let locked_err = SettingsManager::save_image_upload_settings(ResolvedImageUploadSettings {
            mode: ImageUploadMode::FlspeakCloud,
            mode_explicit: true,
            http_put_upload_base: None,
            http_put_public_base: None,
            http_put_token: None,
            cloud_cdk: Some("NEW-CODE".into()),
        });
        assert!(matches!(locked_err, Err(SecretStoreError::Locked(_))));

        SettingsManager::save_image_upload_settings(ResolvedImageUploadSettings {
            mode: ImageUploadMode::TsServer,
            mode_explicit: true,
            http_put_upload_base: None,
            http_put_public_base: None,
            http_put_token: None,
            cloud_cdk: None,
        })
        .unwrap();
        assert_eq!(
            SettingsManager::get_image_upload_settings().unwrap().mode,
            ImageUploadMode::TsServer
        );

        // Reset clears secrets while keeping non-sensitive settings.
        SettingsManager::reset_secret_store().unwrap();
        let after_reset = SettingsManager::get_image_upload_settings().unwrap();
        assert_eq!(after_reset.mode, ImageUploadMode::TsServer);
        assert!(after_reset.mode_explicit);
        assert!(after_reset.cloud_cdk.is_none());
        assert!(after_reset.http_put_token.is_none());

        let _ = std::fs::remove_dir_all(&dir);
    }

    #[tokio::test]
    async fn ensure_initialized_reuses_same_path_without_reloading_or_notifying_audio_listeners() {
        use std::sync::Arc;
        use std::sync::atomic::{AtomicBool, AtomicUsize, Ordering};

        let _guard = TEST_SETTINGS_LOCK.lock().await;
        let dir1 = std::env::temp_dir().join(format!(
            "flspeak-settings-ensure-1-{:x}",
            rand::random::<u64>()
        ));
        let dir2 = std::env::temp_dir().join(format!(
            "flspeak-settings-ensure-2-{:x}",
            rand::random::<u64>()
        ));
        std::fs::create_dir_all(&dir1).unwrap();
        std::fs::create_dir_all(&dir2).unwrap();
        let path1 = dir1.join("preferences.json");
        let path2 = dir2.join("preferences.json");

        let mut initial = AppSettings::default();
        initial.ui.nickname = "BeforeReopen".into();
        SettingsManager::save_atomic(&path1, &initial).unwrap();

        let mut other = AppSettings::default();
        other.ui.nickname = "OtherPath".into();
        SettingsManager::save_atomic(&path2, &other).unwrap();

        SettingsManager::init(path1.clone()).unwrap();
        assert_eq!(SettingsManager::get().unwrap().ui.nickname, "BeforeReopen");

        let active = Arc::new(AtomicBool::new(true));
        let calls = Arc::new(AtomicUsize::new(0));
        {
            let active_cb = Arc::clone(&active);
            let calls_cb = Arc::clone(&calls);
            SettingsManager::subscribe_audio(move |_| {
                if !active_cb.load(Ordering::Relaxed) {
                    return false;
                }
                calls_cb.fetch_add(1, Ordering::SeqCst);
                true
            });
        }

        // Overwrite disk file while singleton already points to path1:
        // ensure_initialized(path1) must take the in-memory fast path with zero reload or listener firing.
        let mut modified = AppSettings::default();
        modified.ui.nickname = "DiskModified".into();
        SettingsManager::save_atomic(&path1, &modified).unwrap();

        SettingsManager::ensure_initialized(path1.clone()).unwrap();
        assert_eq!(SettingsManager::get().unwrap().ui.nickname, "BeforeReopen");
        assert_eq!(calls.load(Ordering::SeqCst), 0);

        // Switching to a different path must reload and notify audio listeners.
        SettingsManager::ensure_initialized(path2.clone()).unwrap();
        assert_eq!(SettingsManager::get().unwrap().ui.nickname, "OtherPath");
        assert_eq!(calls.load(Ordering::SeqCst), 1);

        active.store(false, Ordering::Relaxed);
        let _ = std::fs::remove_dir_all(&dir1);
        let _ = std::fs::remove_dir_all(&dir2);
    }

    #[test]
    fn parse_settings_file_skips_rewrite_when_already_normalized() {
        let dir = std::env::temp_dir().join(format!(
            "flspeak-settings-nosave-{:x}",
            rand::random::<u64>()
        ));
        std::fs::create_dir_all(&dir).unwrap();
        let path = dir.join("preferences.json");

        // Missing file requires initial save.
        let (_, missing_needs_save) = SettingsManager::parse_settings_file(&path).unwrap();
        assert!(missing_needs_save);

        // File written by save_atomic with latest schema needs no rewrite.
        let mut normalized = AppSettings::default();
        normalized.ui.nickname = "CleanUser".into();
        SettingsManager::save_atomic(&path, &normalized).unwrap();
        let (parsed, clean_needs_save) = SettingsManager::parse_settings_file(&path).unwrap();
        assert_eq!(parsed.ui.nickname, "CleanUser");
        assert!(!clean_needs_save);

        // Legacy v4 schema triggers migration write.
        let v4_json = r#"{
            "schemaVersion": 4,
            "network": { "servers": [] },
            "audio": { "vadThreshold": 0.015, "vadHangoverFrames": 15, "pttMode": false, "inputDeviceId": null, "outputDeviceId": null },
            "ui": { "nickname": "LegacyV4" }
        }"#;
        std::fs::write(&path, v4_json).unwrap();
        let (migrated, v4_needs_save) = SettingsManager::parse_settings_file(&path).unwrap();
        assert_eq!(migrated.schema_version, 6);
        assert!(v4_needs_save);

        // Latest v6 file with unknown field and clean values needs no rewrite.
        let clean_v6_extra = r#"{
            "schemaVersion": 6,
            "futureFlag": true,
            "network": { "servers": [] },
            "audio": { "vadThreshold": 0.015, "vadHangoverFrames": 15, "pttMode": false, "inputDeviceId": null, "outputDeviceId": null },
            "ui": { "nickname": "ExtraFieldUser" }
        }"#;
        std::fs::write(&path, clean_v6_extra).unwrap();
        let (parsed_extra, extra_needs_save) = SettingsManager::parse_settings_file(&path).unwrap();
        assert_eq!(parsed_extra.ui.nickname, "ExtraFieldUser");
        assert!(!extra_needs_save);

        // Latest v6 file requiring normalization (trimmed nickname / clamped mic gain) marks dirty.
        let dirty_v6 = r#"{
            "schemaVersion": 6,
            "network": { "servers": [] },
            "audio": { "micGains": [{ "key": "mic-1", "gainDb": 99 }] },
            "ui": { "nickname": "  PaddedUser  " }
        }"#;
        std::fs::write(&path, dirty_v6).unwrap();
        let (parsed_dirty, dirty_needs_save) = SettingsManager::parse_settings_file(&path).unwrap();
        assert_eq!(parsed_dirty.ui.nickname, "PaddedUser");
        assert_eq!(parsed_dirty.audio.mic_gain_for("mic-1"), 20);
        assert!(dirty_needs_save);

        let _ = std::fs::remove_dir_all(&dir);
    }

    #[tokio::test]
    async fn show_server_query_clients_listener_fires_only_on_change_and_prunes_dead_listeners() {
        use std::sync::Arc;
        use std::sync::atomic::{AtomicBool, Ordering};

        let _guard = TEST_SETTINGS_LOCK.lock().await;
        let dir = std::env::temp_dir().join(format!(
            "flspeak-settings-sq-listener-{:x}",
            rand::random::<u64>()
        ));
        std::fs::create_dir_all(&dir).unwrap();
        let path = dir.join("preferences.json");
        SettingsManager::init(path.clone()).unwrap();
        assert!(!SettingsManager::get().unwrap().ui.show_server_query_clients);

        let observed = Arc::new(parking_lot::Mutex::new(Vec::<bool>::new()));
        let active = Arc::new(AtomicBool::new(true));
        {
            let observed_cb = Arc::clone(&observed);
            let active_cb = Arc::clone(&active);
            SettingsManager::subscribe_show_server_query_clients(move |enabled| {
                if !active_cb.load(Ordering::Relaxed) {
                    return false;
                }
                observed_cb.lock().push(enabled);
                true
            });
        }

        // Unrelated UI mutations must not fire the listener.
        SettingsManager::update_ui(|ui| {
            ui.nickname = "NoopQueryToggle".into();
            ui.close_to_tray = false;
        })
        .unwrap();
        assert!(observed.lock().is_empty());

        // Enabling fires once; re-writing the same value is a no-op.
        SettingsManager::update_preferences_from_json(
            r#"{"nickname":"NoopQueryToggle","showServerQueryClients":true}"#,
            None,
        )
        .unwrap();
        assert_eq!(*observed.lock(), vec![true]);
        SettingsManager::update_preferences_from_json(
            r#"{"nickname":"NoopQueryToggle","showServerQueryClients":true}"#,
            None,
        )
        .unwrap();
        assert_eq!(*observed.lock(), vec![true]);

        // Disabling fires once with false.
        SettingsManager::update_preferences_from_json(
            r#"{"nickname":"NoopQueryToggle","showServerQueryClients":false}"#,
            None,
        )
        .unwrap();
        assert_eq!(*observed.lock(), vec![true, false]);

        // Returning false unregisters the listener.
        active.store(false, Ordering::Relaxed);
        SettingsManager::update_ui(|ui| ui.show_server_query_clients = true).unwrap();
        assert_eq!(*observed.lock(), vec![true, false]);

        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn legacy_flat_json_migrates_show_server_query_clients() {
        let dir = std::env::temp_dir().join(format!(
            "flspeak-settings-legacy-sq-{:x}",
            rand::random::<u64>()
        ));
        std::fs::create_dir_all(&dir).unwrap();
        let path = dir.join("preferences.json");

        std::fs::write(
            &path,
            r#"{"nickname":"LegacySq","showServerQueryClients":true}"#,
        )
        .unwrap();
        let migrated = SettingsManager::load_and_migrate(&path).unwrap();
        assert!(migrated.ui.show_server_query_clients);

        std::fs::write(&path, r#"{"nickname":"LegacySqDefault"}"#).unwrap();
        let migrated_default = SettingsManager::load_and_migrate(&path).unwrap();
        assert!(!migrated_default.ui.show_server_query_clients);

        let _ = std::fs::remove_dir_all(&dir);
    }
}
