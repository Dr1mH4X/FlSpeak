//! 设置 Schema：子结构体挂到 `AppSettings`，全部带 `#[serde(default, rename_all = "camelCase")]`。

use std::collections::{BTreeMap, HashMap};
use std::fmt;

use serde::{Deserialize, Serialize};
use server::ServerProfile;

/// 根配置结构体。
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(default, rename_all = "camelCase")]
pub struct AppSettings {
    /// 配置 Schema 版本号。
    pub schema_version: u32,
    /// 网络与服务器配置。
    pub network: NetworkSettings,
    /// 音频输入输出与语音感应参数。
    pub audio: AudioSettings,
    /// 用户界面与交互偏好。
    pub ui: UiSettings,
    /// 非敏感图片上传偏好（敏感凭据独立存于 `SecretStore`）。
    #[serde(default)]
    pub image_upload: ImageUploadSettings,
}

impl Default for AppSettings {
    fn default() -> Self {
        Self {
            schema_version: 6,
            network: NetworkSettings::default(),
            audio: AudioSettings::default(),
            ui: UiSettings::default(),
            image_upload: ImageUploadSettings::default(),
        }
    }
}

/// 聊天图片上传模式。
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum ImageUploadMode {
    TsServer,
    #[default]
    FlspeakCloud,
    CustomHttpPut,
}

/// 持久化于 `preferences.json` 的非敏感图片上传设置。
#[derive(Debug, Clone, PartialEq, Eq, Default, Serialize, Deserialize)]
#[serde(default, rename_all = "camelCase")]
pub struct ImageUploadSettings {
    pub mode: ImageUploadMode,
    pub mode_explicit: bool,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub http_put_upload_base: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub http_put_public_base: Option<String>,
}

/// 内存合并后的完整图片上传设置（含受保护凭据字段，仅用于跨边界读取与写入）。
#[derive(Clone, Default, PartialEq, Eq)]
pub struct ResolvedImageUploadSettings {
    pub mode: ImageUploadMode,
    pub mode_explicit: bool,
    pub http_put_upload_base: Option<String>,
    pub http_put_public_base: Option<String>,
    pub http_put_token: Option<String>,
    pub cloud_cdk: Option<String>,
}

impl fmt::Debug for ResolvedImageUploadSettings {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        let mark = |opt: &Option<String>| {
            if opt.as_deref().is_some_and(|v| !v.is_empty()) {
                "[redacted]"
            } else {
                "None"
            }
        };
        f.debug_struct("ResolvedImageUploadSettings")
            .field("mode", &self.mode)
            .field("mode_explicit", &self.mode_explicit)
            .field("http_put_upload_base", &self.http_put_upload_base)
            .field("http_put_public_base", &self.http_put_public_base)
            .field("http_put_token", &mark(&self.http_put_token))
            .field("cloud_cdk", &mark(&self.cloud_cdk))
            .finish()
    }
}

/// 网络与服务器配置项。
///
/// 注意：协议与运行常量（如握手超时、快照间隔、历史限制）保持在代码内硬编码，
/// 避免写入配置持久化文件，此处只收纳用户真正可配置的数据。
#[derive(Debug, Clone, PartialEq, Default, Serialize, Deserialize)]
#[serde(default, rename_all = "camelCase")]
pub struct NetworkSettings {
    /// 登记的服务器列表。
    pub servers: Vec<ServerProfile>,
}

fn default_true() -> bool {
    true
}

/// 隐式记忆的输入设备增益条目上限（按最近使用淘汰）。
pub const MAX_REMEMBERED_MIC_GAINS: usize = 32;
/// 按成员全局 UID 持久化的本地音量/本地静音条目上限（按最近使用淘汰）。
pub const MAX_REMEMBERED_MEMBER_AUDIO: usize = 256;

fn default_sound_cue_volume() -> u32 {
    100
}

/// 单台物理输入设备的记忆增益（按最近使用顺序排列，队尾为最近更新）。
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct DeviceMicGain {
    pub key: String,
    pub gain_db: i32,
}

/// 单个远端成员（按全局 UID）的本地音量偏移与本地静音覆盖。
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct MemberAudioOverride {
    pub uid: String,
    #[serde(default)]
    pub volume_offset_percent: i32,
    #[serde(default)]
    pub muted: bool,
}

/// 七类事件提示音的分组开关。
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(default, rename_all = "camelCase")]
pub struct SoundCueEventToggles {
    #[serde(default = "default_true")]
    pub connection: bool,
    #[serde(default = "default_true")]
    pub channel: bool,
    #[serde(default = "default_true")]
    pub poke: bool,
    #[serde(default = "default_true")]
    pub direct_message: bool,
    #[serde(default = "default_true")]
    pub microphone: bool,
    #[serde(default = "default_true")]
    pub speaker: bool,
    #[serde(default = "default_true")]
    pub screen_share: bool,
}

impl Default for SoundCueEventToggles {
    fn default() -> Self {
        Self {
            connection: true,
            channel: true,
            poke: true,
            direct_message: true,
            microphone: true,
            speaker: true,
            screen_share: true,
        }
    }
}

impl SoundCueEventToggles {
    pub fn is_enabled(&self, group: audio::cues::CueGroup) -> bool {
        match group {
            audio::cues::CueGroup::Connection => self.connection,
            audio::cues::CueGroup::Channel => self.channel,
            audio::cues::CueGroup::Poke => self.poke,
            audio::cues::CueGroup::DirectMessage => self.direct_message,
            audio::cues::CueGroup::Microphone => self.microphone,
            audio::cues::CueGroup::Speaker => self.speaker,
            audio::cues::CueGroup::ScreenShare => self.screen_share,
        }
    }
}

/// 本地事件提示音持久化设置。
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(default, rename_all = "camelCase")]
pub struct SoundCuesSettings {
    #[serde(default = "default_true")]
    pub enabled: bool,
    #[serde(default = "default_sound_cue_volume")]
    pub volume_percent: u32,
    #[serde(default)]
    pub events: SoundCueEventToggles,
    /// `cue_id -> filename` (single safe path segment under `<store_dir>/sound_cues/`).
    #[serde(default)]
    pub custom_files: BTreeMap<String, String>,
}

impl Default for SoundCuesSettings {
    fn default() -> Self {
        Self {
            enabled: true,
            volume_percent: default_sound_cue_volume(),
            events: SoundCueEventToggles::default(),
            custom_files: BTreeMap::new(),
        }
    }
}

/// 音频参数设置。
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(default, rename_all = "camelCase")]
pub struct AudioSettings {
    /// 语音感应门限能量（VAD threshold）。
    pub vad_threshold: f32,
    /// 语音感应判定静音后的挂断保留帧数（每帧 20ms）。
    pub vad_hangover_frames: usize,
    /// 是否开启按住说话模式。
    pub ptt_mode: bool,
    /// 是否启用 DeepFilterNet3 语音降噪（仅对 Opus Voice 单声道生效）。
    #[serde(default = "default_true")]
    pub noise_suppression: bool,
    /// 用户选择的音频输入设备 ID（None 表示系统默认）。
    pub input_device_id: Option<String>,
    /// 用户选择的音频输出设备 ID（None 表示系统默认）。
    pub output_device_id: Option<String>,
    /// 按输入设备稳定指纹隐式记忆的麦克风增益（dB），未命中或为 0 dB 时不占槽位。
    #[serde(default)]
    pub mic_gains: Vec<DeviceMicGain>,
    /// 按成员全局 UID 记忆的本地音量与本地静音设置（LRU 上限 256）。
    #[serde(default)]
    pub member_audio: Vec<MemberAudioOverride>,
    /// 本地事件提示音开关、音量与自定义音频映射。
    #[serde(default)]
    pub sound_cues: SoundCuesSettings,
}

impl Default for AudioSettings {
    fn default() -> Self {
        Self {
            vad_threshold: 0.015,
            vad_hangover_frames: 15,
            ptt_mode: false,
            noise_suppression: true,
            input_device_id: None,
            output_device_id: None,
            mic_gains: Vec::new(),
            member_audio: Vec::new(),
            sound_cues: SoundCuesSettings::default(),
        }
    }
}

impl AudioSettings {
    pub fn normalize_device_key(key: &str) -> &str {
        let trimmed = key.trim();
        if trimmed.is_empty() {
            audio::recovery::DEFAULT_DEVICE_MEMORY_KEY
        } else {
            trimmed
        }
    }

    pub fn lookup_mic_gain(entries: &[DeviceMicGain], key: &str) -> i32 {
        let normalized = Self::normalize_device_key(key);
        entries
            .iter()
            .rev()
            .find(|entry| entry.key == normalized)
            .map_or(audio::gain::DEFAULT_MIC_GAIN_DB, |entry| {
                audio::gain::clamp_mic_gain_db(entry.gain_db)
            })
    }

    pub fn upsert_mic_gain(entries: &mut Vec<DeviceMicGain>, key: &str, gain_db: i32) {
        let normalized = Self::normalize_device_key(key);
        let clamped = audio::gain::clamp_mic_gain_db(gain_db);
        entries.retain(|entry| entry.key != normalized);
        if clamped == audio::gain::DEFAULT_MIC_GAIN_DB {
            return;
        }
        entries.push(DeviceMicGain {
            key: normalized.to_string(),
            gain_db: clamped,
        });
        if entries.len() > MAX_REMEMBERED_MIC_GAINS {
            let excess = entries.len() - MAX_REMEMBERED_MIC_GAINS;
            entries.drain(..excess);
        }
    }

    pub fn mic_gain_for(&self, key: &str) -> i32 {
        Self::lookup_mic_gain(&self.mic_gains, key)
    }

    pub fn set_mic_gain_for(&mut self, key: &str, gain_db: i32) {
        Self::upsert_mic_gain(&mut self.mic_gains, key, gain_db);
    }

    pub fn normalize_mic_gains(&mut self) -> bool {
        let original = std::mem::take(&mut self.mic_gains);
        for entry in &original {
            Self::upsert_mic_gain(&mut self.mic_gains, &entry.key, entry.gain_db);
        }
        self.mic_gains != original
    }

    pub fn lookup_member_audio(
        entries: &[MemberAudioOverride],
        uid: &str,
    ) -> audio::member_audio::MemberAudioParams {
        let trimmed = uid.trim();
        if trimmed.is_empty() {
            return audio::member_audio::MemberAudioParams::default();
        }
        entries
            .iter()
            .rev()
            .find(|entry| entry.uid == trimmed)
            .map_or_else(audio::member_audio::MemberAudioParams::default, |entry| {
                audio::member_audio::MemberAudioParams::normalized(
                    entry.volume_offset_percent,
                    entry.muted,
                )
            })
    }

    pub fn upsert_member_audio(
        entries: &mut Vec<MemberAudioOverride>,
        uid: &str,
        volume_offset_percent: i32,
        muted: bool,
    ) {
        let trimmed = uid.trim();
        if trimmed.is_empty() {
            return;
        }
        let params =
            audio::member_audio::MemberAudioParams::normalized(volume_offset_percent, muted);
        entries.retain(|entry| entry.uid != trimmed);
        if params.is_default() {
            return;
        }
        entries.push(MemberAudioOverride {
            uid: trimmed.to_string(),
            volume_offset_percent: params.volume_offset_percent,
            muted: params.muted,
        });
        if entries.len() > MAX_REMEMBERED_MEMBER_AUDIO {
            let excess = entries.len() - MAX_REMEMBERED_MEMBER_AUDIO;
            entries.drain(..excess);
        }
    }

    pub fn normalize_member_audio(&mut self) -> bool {
        let original = std::mem::take(&mut self.member_audio);
        for entry in &original {
            Self::upsert_member_audio(
                &mut self.member_audio,
                &entry.uid,
                entry.volume_offset_percent,
                entry.muted,
            );
        }
        self.member_audio != original
    }

    pub fn normalize_sound_cues(&mut self) -> bool {
        let mut changed = false;
        let clamped_volume = self.sound_cues.volume_percent.min(100);
        if self.sound_cues.volume_percent != clamped_volume {
            self.sound_cues.volume_percent = clamped_volume;
            changed = true;
        }
        let prev_len = self.sound_cues.custom_files.len();
        self.sound_cues.custom_files.retain(|cue_id, filename| {
            audio::cues::SoundCueKind::from_id(cue_id).is_some()
                && crate::sound_cues::is_safe_cue_filename(filename)
        });
        if self.sound_cues.custom_files.len() != prev_len {
            changed = true;
        }
        changed
    }
}

/// 快捷键修饰键有效位掩码（低 4 位：Ctrl / Shift / Alt / Meta）。
pub const HOTKEY_MODIFIER_MASK: u32 = 0x0F;

/// 单个快捷键绑定：键盘 `LogicalKeyboardKey.keyId` 或鼠标侧键合成 `keyId` 与修饰键位掩码。
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default, Serialize, Deserialize)]
#[serde(default, rename_all = "camelCase")]
pub struct HotkeyBinding {
    pub key_id: i64,
    pub modifiers: u32,
}

/// 界面与交互偏好设置。
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(default, rename_all = "camelCase")]
pub struct UiSettings {
    /// 客户端昵称。
    pub nickname: String,
    /// 主题模式：system / light / dark。
    pub theme: String,
    /// 是否启用深色纯黑背景。
    pub pure_black: bool,
    /// 当前主题种子色（ARGB32）。
    #[serde(
        default = "UiSettings::default_primary_color",
        deserialize_with = "UiSettings::deserialize_primary_color"
    )]
    pub primary_color: u32,
    /// 主题预设与自定义色板列表（ARGB32）。
    #[serde(default = "UiSettings::default_primary_colors")]
    pub primary_colors: Vec<u32>,
    /// 主题色彩生成风格：vivid / tinted / soft / monochrome。
    pub color_style: String,
    /// 窄屏是否启用悬浮底部导航栏（否则停靠底边）。
    pub floating_navigation_bar: bool,
    /// 自定义全局字体族名称（None 表示跟随默认字体）。
    pub font_family: Option<String>,
    /// 是否启用自定义全局字体缩放。
    pub text_scale_enabled: bool,
    /// 自定义字体缩放倍率（0.8 - 1.4）。
    pub text_scale: f64,
    /// 动效设置：system / on / off。
    pub motion: String,
    /// 液态玻璃效果档位：none / standard / ultra。
    pub liquid_glass: String,
    /// 多动作快捷键映射（action wireId -> HotkeyBinding）。
    #[serde(default, deserialize_with = "UiSettings::deserialize_hotkeys")]
    pub hotkeys: BTreeMap<String, HotkeyBinding>,
    /// 按住说话快捷键键码（键盘或鼠标侧键合成 keyId）。
    #[serde(default, deserialize_with = "UiSettings::deserialize_ptt_hotkey")]
    pub ptt_hotkey: Option<i64>,
    /// 频道栏宽度（逻辑像素）。
    pub channel_panel_width: Option<f64>,
    /// 电平条跟随源：microphone / received。
    pub voice_meter_source: String,
    /// 语言编码（如 zh / en，None 为跟随系统）。
    pub locale: Option<String>,
    /// 服务器最后连接时间戳映射（server_id -> timestamp ms）。
    pub last_connected: HashMap<String, u64>,
    /// 服务器自定义图标映射（server_id -> icon_id）。
    pub server_icons: HashMap<String, String>,
    /// 各服务器频道树已折叠的父频道 ID 列表（server_id -> sorted positive channel IDs）。
    #[serde(
        default,
        deserialize_with = "UiSettings::deserialize_collapsed_channels"
    )]
    pub collapsed_channels: BTreeMap<String, Vec<u64>>,
    /// 屏幕共享默认分辨率档位：720p / 1080p。
    pub screen_share_resolution: String,
    /// 屏幕共享默认帧率档位：30 / 60。
    pub screen_share_frame_rate: u32,
    /// 屏幕共享视频编码与硬件加速偏好：vp8 / h264。
    pub screen_share_codec: String,
    /// 屏幕共享弱网降级策略：maintainResolution / maintainFramerate。
    pub screen_share_degradation: String,
    /// 是否在启动时自动检查更新。
    pub auto_check_update: bool,
    /// 关闭主窗口时是否隐藏至系统托盘（仅桌面端生效）。
    #[serde(default = "default_true")]
    pub close_to_tray: bool,
    /// 是否显示 ServerQuery 客户端（联动成员可见性与频道进出提示音）。
    #[serde(default)]
    pub show_server_query_clients: bool,
    /// 日志等级：debug / info / warning / error。
    pub log_level: String,
}

impl UiSettings {
    /// 默认昵称常量。
    pub const DEFAULT_NICKNAME: &'static str = "FlSpeakUser";
    pub const PUSH_TO_TALK_ACTION: &'static str = "pushToTalk";

    /// 默认主题主色（ARGB32）。
    pub const DEFAULT_PRIMARY_COLOR: u32 = 0xFFC4_4D78;

    /// 默认色板列表（首项为品牌默认色，其余对齐经典系统色板）。
    pub const DEFAULT_PRIMARY_COLORS: [u32; 9] = [
        Self::DEFAULT_PRIMARY_COLOR,
        0xFF00_7AFF,
        0xFFCB_30E0,
        0xFFFF_2D55,
        0xFFFF_383C,
        0xFFFF_8D28,
        0xFFFF_CC00,
        0xFF34_C759,
        0xFF8E_8E93,
    ];

    pub fn default_primary_color() -> u32 {
        Self::DEFAULT_PRIMARY_COLOR
    }

    pub fn default_primary_colors() -> Vec<u32> {
        Self::DEFAULT_PRIMARY_COLORS.to_vec()
    }

    fn deserialize_primary_color<'de, D>(deserializer: D) -> Result<u32, D::Error>
    where
        D: serde::Deserializer<'de>,
    {
        Ok(Option::<u32>::deserialize(deserializer)?.unwrap_or(Self::DEFAULT_PRIMARY_COLOR))
    }

    /// 当前构建形态的默认日志等级。
    pub fn default_log_level() -> &'static str {
        if cfg!(debug_assertions) {
            "debug"
        } else {
            "info"
        }
    }

    /// 规范化昵称：去除前后空白字符，若为空值则自动回退为默认昵称；字段发生变化时返回 `true`。
    pub fn normalize_nickname(&mut self) -> bool {
        let trimmed = self.nickname.trim();
        let target = if trimmed.is_empty() {
            Self::DEFAULT_NICKNAME
        } else {
            trimmed
        };
        if self.nickname == target {
            return false;
        }
        self.nickname = target.to_string();
        true
    }

    pub(crate) fn sanitize_hotkey_modifiers(action: &str, modifiers: u32) -> u32 {
        if action == Self::PUSH_TO_TALK_ACTION {
            0
        } else {
            modifiers & HOTKEY_MODIFIER_MASK
        }
    }

    pub(crate) fn parse_hotkeys_value(
        value: &serde_json::Value,
    ) -> BTreeMap<String, HotkeyBinding> {
        let Some(map) = value.as_object() else {
            return BTreeMap::new();
        };
        let mut result = BTreeMap::new();
        for (action, entry) in map {
            let Some(obj) = entry.as_object() else {
                continue;
            };
            let Some(key_id) = obj.get("keyId").and_then(serde_json::Value::as_i64) else {
                continue;
            };
            if key_id <= 0 {
                continue;
            }
            let raw_modifiers = match obj.get("modifiers") {
                None | Some(serde_json::Value::Null) => 0,
                Some(val) => match val.as_u64().and_then(|n| u32::try_from(n).ok()) {
                    Some(bits) => bits,
                    None => continue,
                },
            };
            let modifiers = Self::sanitize_hotkey_modifiers(action, raw_modifiers);
            result.insert(action.clone(), HotkeyBinding { key_id, modifiers });
        }
        result
    }

    fn deserialize_hotkeys<'de, D>(
        deserializer: D,
    ) -> Result<BTreeMap<String, HotkeyBinding>, D::Error>
    where
        D: serde::Deserializer<'de>,
    {
        let value = serde_json::Value::deserialize(deserializer)?;
        Ok(Self::parse_hotkeys_value(&value))
    }

    fn deserialize_ptt_hotkey<'de, D>(deserializer: D) -> Result<Option<i64>, D::Error>
    where
        D: serde::Deserializer<'de>,
    {
        let value = serde_json::Value::deserialize(deserializer)?;
        Ok(value.as_i64().filter(|&id| id > 0))
    }

    fn sanitize_hotkeys(&mut self) -> bool {
        let prev_len = self.hotkeys.len();
        self.hotkeys.retain(|_, binding| binding.key_id > 0);
        let mut changed = self.hotkeys.len() != prev_len;
        for (action, binding) in &mut self.hotkeys {
            let sanitized = Self::sanitize_hotkey_modifiers(action, binding.modifiers);
            if binding.modifiers != sanitized {
                binding.modifiers = sanitized;
                changed = true;
            }
        }
        changed
    }

    /// 规范化所有快捷键修饰键，并将 `ptt_hotkey` 同步为 `pushToTalk` 绑定键码；字段发生变化时返回 `true`。
    pub fn sync_ptt_hotkey(&mut self) -> bool {
        let mut changed = self.sanitize_hotkeys();
        let next_ptt = self
            .hotkeys
            .get(Self::PUSH_TO_TALK_ACTION)
            .filter(|binding| binding.modifiers == 0 && binding.key_id > 0)
            .map(|binding| binding.key_id);
        if self.ptt_hotkey != next_ptt {
            self.ptt_hotkey = next_ptt;
            changed = true;
        }
        changed
    }

    /// 对齐 `hotkeys` 与遗留 `ptt_hotkey`：
    /// 清理无效键码并按动作规则裁剪修饰键；当 `hotkeys` 缺少 `pushToTalk` 且 `ptt_hotkey`
    /// 为正整数时自动回填，随后同步 `ptt_hotkey`；字段发生变化时返回 `true`。
    pub fn normalize_hotkeys(&mut self) -> bool {
        let mut changed = self.sanitize_hotkeys();
        if !self.hotkeys.contains_key(Self::PUSH_TO_TALK_ACTION)
            && let Some(key_id) = self.ptt_hotkey.filter(|&id| id > 0)
        {
            self.hotkeys.insert(
                Self::PUSH_TO_TALK_ACTION.to_string(),
                HotkeyBinding {
                    key_id,
                    modifiers: 0,
                },
            );
            changed = true;
        }
        changed |= self.sync_ptt_hotkey();
        changed
    }

    pub(crate) fn parse_collapsed_channels_value(
        value: &serde_json::Value,
    ) -> BTreeMap<String, Vec<u64>> {
        let Some(map) = value.as_object() else {
            return BTreeMap::new();
        };
        let mut result = BTreeMap::new();
        for (server_id, raw_ids) in map {
            let trimmed = server_id.trim();
            if trimmed.is_empty() {
                continue;
            }
            let Some(arr) = raw_ids.as_array() else {
                continue;
            };
            let mut ids: Vec<u64> = arr
                .iter()
                .filter_map(serde_json::Value::as_u64)
                .filter(|&id| id > 0)
                .collect();
            ids.sort_unstable();
            ids.dedup();
            if !ids.is_empty() {
                result.insert(trimmed.to_string(), ids);
            }
        }
        result
    }

    fn deserialize_collapsed_channels<'de, D>(
        deserializer: D,
    ) -> Result<BTreeMap<String, Vec<u64>>, D::Error>
    where
        D: serde::Deserializer<'de>,
    {
        let value = serde_json::Value::deserialize(deserializer)?;
        Ok(Self::parse_collapsed_channels_value(&value))
    }

    /// 归一化折叠频道映射：过滤空白服务器键、非正数 ID、去重排序并移除空条目；字段发生变化时返回 `true`。
    pub fn normalize_collapsed_channels(&mut self) -> bool {
        let original = std::mem::take(&mut self.collapsed_channels);
        for (server_id, ids) in &original {
            let trimmed = server_id.trim();
            if trimmed.is_empty() {
                continue;
            }
            let filtered: Vec<u64> = ids.iter().copied().filter(|&id| id > 0).collect();
            if filtered.is_empty() {
                continue;
            }
            let entry = self
                .collapsed_channels
                .entry(trimmed.to_string())
                .or_default();
            entry.extend(filtered);
            entry.sort_unstable();
            entry.dedup();
        }
        self.collapsed_channels != original
    }
}

impl Default for UiSettings {
    fn default() -> Self {
        Self {
            nickname: Self::DEFAULT_NICKNAME.to_string(),
            theme: "system".to_string(),
            pure_black: false,
            primary_color: Self::DEFAULT_PRIMARY_COLOR,
            primary_colors: Self::DEFAULT_PRIMARY_COLORS.to_vec(),
            color_style: "vivid".to_string(),
            floating_navigation_bar: true,
            font_family: None,
            text_scale_enabled: false,
            text_scale: 1.0,
            motion: "system".to_string(),
            liquid_glass: "none".to_string(),
            hotkeys: BTreeMap::new(),
            ptt_hotkey: None,
            channel_panel_width: None,
            voice_meter_source: "microphone".to_string(),
            locale: None,
            last_connected: HashMap::new(),
            server_icons: HashMap::new(),
            collapsed_channels: BTreeMap::new(),
            screen_share_resolution: "720p".to_string(),
            screen_share_frame_rate: 30,
            screen_share_codec: "h264".to_string(),
            screen_share_degradation: "maintainFramerate".to_string(),
            auto_check_update: true,
            close_to_tray: true,
            show_server_query_clients: false,
            log_level: Self::default_log_level().to_string(),
        }
    }
}

#[cfg(test)]
mod tests {
    use super::{AudioSettings, HotkeyBinding, UiSettings};

    #[test]
    fn audio_settings_noise_suppression_defaults_to_true_and_backfills_legacy_json() {
        assert!(AudioSettings::default().noise_suppression);
        let legacy: AudioSettings =
            serde_json::from_str(r#"{"vadThreshold":0.02,"vadHangoverFrames":10,"pttMode":true}"#)
                .unwrap();
        assert!(legacy.noise_suppression);
        assert_eq!(legacy.vad_threshold, 0.02);
        assert!(legacy.ptt_mode);

        let disabled: AudioSettings =
            serde_json::from_str(r#"{"noiseSuppression":false}"#).unwrap();
        assert!(!disabled.noise_suppression);
    }

    #[test]
    fn audio_settings_mic_gains_enforce_clamping_zero_eviction_and_lru_cap() {
        use super::MAX_REMEMBERED_MIC_GAINS;

        let mut audio = AudioSettings::default();
        assert_eq!(audio.mic_gain_for("mic-a"), 0);

        for idx in 0..(MAX_REMEMBERED_MIC_GAINS + 4) {
            audio.set_mic_gain_for(&format!("mic-{idx}"), 10);
        }
        assert_eq!(audio.mic_gains.len(), MAX_REMEMBERED_MIC_GAINS);
        assert_eq!(audio.mic_gain_for("mic-0"), 0);
        assert_eq!(audio.mic_gain_for("mic-3"), 0);
        assert_eq!(audio.mic_gain_for("mic-4"), 10);

        // 更新已有设备会将其提升至最近使用队尾，并截断超界分贝值。
        audio.set_mic_gain_for("mic-4", 99);
        assert_eq!(audio.mic_gain_for("mic-4"), 20);
        audio.set_mic_gain_for("mic-extra", -45);
        assert_eq!(audio.mic_gain_for("mic-4"), 20);
        assert_eq!(audio.mic_gain_for("mic-5"), 0);
        assert_eq!(audio.mic_gain_for("mic-extra"), -20);

        // 归零即释放记忆槽位，查询仍返回 0 dB。
        audio.set_mic_gain_for("mic-4", 0);
        assert_eq!(audio.mic_gain_for("mic-4"), 0);
        assert_eq!(audio.mic_gains.len(), MAX_REMEMBERED_MIC_GAINS - 1);
    }

    #[test]
    fn ui_settings_screen_share_defaults_match_spec() {
        let ui = UiSettings::default();
        assert_eq!(ui.liquid_glass, "none");
        assert!(!ui.pure_black);
        assert_eq!(ui.primary_color, UiSettings::DEFAULT_PRIMARY_COLOR);
        assert_eq!(ui.primary_colors, UiSettings::DEFAULT_PRIMARY_COLORS);
        assert_eq!(ui.color_style, "vivid");
        assert!(ui.floating_navigation_bar);
        assert_eq!(ui.font_family, None);
        assert!(!ui.text_scale_enabled);
        assert_eq!(ui.text_scale, 1.0);
        assert_eq!(ui.screen_share_resolution, "720p");
        assert_eq!(ui.screen_share_frame_rate, 30);
        assert_eq!(ui.screen_share_codec, "h264");
        assert_eq!(ui.screen_share_degradation, "maintainFramerate");
    }

    #[test]
    fn ui_settings_backfills_missing_theme_fields_from_legacy_json() {
        let ui: UiSettings =
            serde_json::from_str(r#"{"nickname":"Alice","primaryColor":null}"#).unwrap();
        assert_eq!(ui.nickname, "Alice");
        assert_eq!(ui.primary_color, UiSettings::DEFAULT_PRIMARY_COLOR);
        assert_eq!(ui.primary_colors, UiSettings::DEFAULT_PRIMARY_COLORS);
        assert!(ui.floating_navigation_bar);
    }

    #[test]
    fn ui_settings_hotkeys_default_and_camel_case_round_trip() {
        let mut ui = UiSettings::default();
        assert!(ui.hotkeys.is_empty());
        assert_eq!(ui.ptt_hotkey, None);

        let bindings = [
            ("toggleMic", 0x6D_i64, 1_u32 | 2_u32),
            ("toggleSpeaker", 0x0010_0000_0801_i64, 4_u32),
            ("pushToTalk", 0x20_i64, 0_u32),
            ("toggleAway", 0x61_i64, 8_u32),
            ("toggleVoiceMode", 0x76_i64, 1_u32 | 2_u32 | 4_u32 | 8_u32),
        ];
        for (action, key_id, modifiers) in bindings {
            ui.hotkeys
                .insert(action.to_string(), HotkeyBinding { key_id, modifiers });
        }
        ui.normalize_hotkeys();
        assert_eq!(ui.ptt_hotkey, Some(0x20));

        let encoded = serde_json::to_value(&ui).unwrap();
        assert_eq!(encoded["hotkeys"]["toggleMic"]["keyId"], 0x6D);
        assert_eq!(encoded["hotkeys"]["toggleMic"]["modifiers"], 3);
        assert_eq!(
            encoded["hotkeys"]["toggleSpeaker"]["keyId"],
            0x0010_0000_0801_i64
        );
        assert_eq!(encoded["pttHotkey"], 0x20);

        let decoded: UiSettings = serde_json::from_value(encoded).unwrap();
        assert_eq!(decoded.hotkeys, ui.hotkeys);
        assert_eq!(decoded.ptt_hotkey, Some(0x20));
    }

    #[test]
    fn ui_settings_hotkeys_ignores_null_and_malformed_entries() {
        let null_hotkeys: UiSettings =
            serde_json::from_str(r#"{"nickname":"Alice","hotkeys":null}"#).unwrap();
        assert!(null_hotkeys.hotkeys.is_empty());

        let array_hotkeys: UiSettings =
            serde_json::from_str(r#"{"nickname":"Alice","hotkeys":[1,2,3]}"#).unwrap();
        assert!(array_hotkeys.hotkeys.is_empty());

        let mixed: UiSettings = serde_json::from_str(
            r#"{
                "hotkeys": {
                    "toggleMic": {"keyId": 65},
                    "toggleSpeaker": {"keyId": 66, "modifiers": null},
                    "toggleAway": {"keyId": 67, "modifiers": 5},
                    "missingKey": {"modifiers": 1},
                    "zeroKey": {"keyId": 0, "modifiers": 0},
                    "negativeKey": {"keyId": -42, "modifiers": 0},
                    "stringKey": {"keyId": "65", "modifiers": 0},
                    "negativeModifiers": {"keyId": 68, "modifiers": -1},
                    "stringModifiers": {"keyId": 69, "modifiers": "ctrl"},
                    "nonObject": "bad"
                }
            }"#,
        )
        .unwrap();

        assert_eq!(mixed.hotkeys.len(), 3);
        assert_eq!(
            mixed.hotkeys.get("toggleMic"),
            Some(&HotkeyBinding {
                key_id: 65,
                modifiers: 0
            })
        );
        assert_eq!(
            mixed.hotkeys.get("toggleSpeaker"),
            Some(&HotkeyBinding {
                key_id: 66,
                modifiers: 0
            })
        );
        assert_eq!(
            mixed.hotkeys.get("toggleAway"),
            Some(&HotkeyBinding {
                key_id: 67,
                modifiers: 5
            })
        );
    }

    #[test]
    fn ui_settings_normalize_hotkeys_backfills_and_syncs_ptt_hotkey() {
        let mut legacy = UiSettings {
            ptt_hotkey: Some(42),
            ..UiSettings::default()
        };
        legacy.normalize_hotkeys();
        assert_eq!(
            legacy.hotkeys.get("pushToTalk"),
            Some(&HotkeyBinding {
                key_id: 42,
                modifiers: 0
            })
        );
        assert_eq!(legacy.ptt_hotkey, Some(42));

        let mut invalid_legacy = UiSettings {
            ptt_hotkey: Some(0),
            ..UiSettings::default()
        };
        invalid_legacy.normalize_hotkeys();
        assert!(!invalid_legacy.hotkeys.contains_key("pushToTalk"));
        assert_eq!(invalid_legacy.ptt_hotkey, None);

        let mut modified_ptt = UiSettings {
            ptt_hotkey: Some(42),
            ..UiSettings::default()
        };
        modified_ptt.hotkeys.insert(
            "pushToTalk".to_string(),
            HotkeyBinding {
                key_id: 99,
                modifiers: 5,
            },
        );
        modified_ptt.hotkeys.insert(
            "toggleMic".to_string(),
            HotkeyBinding {
                key_id: 65,
                modifiers: 17,
            },
        );
        modified_ptt.normalize_hotkeys();
        assert_eq!(
            modified_ptt.hotkeys.get("pushToTalk"),
            Some(&HotkeyBinding {
                key_id: 99,
                modifiers: 0
            })
        );
        assert_eq!(
            modified_ptt.hotkeys.get("toggleMic"),
            Some(&HotkeyBinding {
                key_id: 65,
                modifiers: 1
            })
        );
        assert_eq!(modified_ptt.ptt_hotkey, Some(99));

        let mut synced_ptt = UiSettings::default();
        synced_ptt.hotkeys.insert(
            "pushToTalk".to_string(),
            HotkeyBinding {
                key_id: 88,
                modifiers: 5,
            },
        );
        synced_ptt.hotkeys.insert(
            "toggleSpeaker".to_string(),
            HotkeyBinding {
                key_id: 68,
                modifiers: 17,
            },
        );
        synced_ptt.sync_ptt_hotkey();
        assert_eq!(
            synced_ptt.hotkeys.get("pushToTalk"),
            Some(&HotkeyBinding {
                key_id: 88,
                modifiers: 0
            })
        );
        assert_eq!(
            synced_ptt.hotkeys.get("toggleSpeaker"),
            Some(&HotkeyBinding {
                key_id: 68,
                modifiers: 1
            })
        );
        assert_eq!(synced_ptt.ptt_hotkey, Some(88));

        let mut plain_ptt = UiSettings {
            ptt_hotkey: Some(42),
            ..UiSettings::default()
        };
        plain_ptt.hotkeys.insert(
            "pushToTalk".to_string(),
            HotkeyBinding {
                key_id: 99,
                modifiers: 0,
            },
        );
        plain_ptt.normalize_hotkeys();
        assert_eq!(plain_ptt.ptt_hotkey, Some(99));
    }

    #[test]
    fn ui_settings_deserializes_ptt_hotkey_resiliently_and_sanitizes_modifiers() {
        let parsed: UiSettings = serde_json::from_str(
            r#"{
                "nickname": "KeepNick",
                "pttHotkey": "not-an-int",
                "hotkeys": {
                    "pushToTalk": {"keyId": 99, "modifiers": 5},
                    "toggleMic": {"keyId": 65, "modifiers": 17}
                }
            }"#,
        )
        .unwrap();
        assert_eq!(parsed.nickname, "KeepNick");
        assert_eq!(parsed.ptt_hotkey, None);
        assert_eq!(
            parsed.hotkeys.get("pushToTalk"),
            Some(&HotkeyBinding {
                key_id: 99,
                modifiers: 0
            })
        );
        assert_eq!(
            parsed.hotkeys.get("toggleMic"),
            Some(&HotkeyBinding {
                key_id: 65,
                modifiers: 1
            })
        );

        for raw_ptt in [r#"null"#, r#"0"#, r#"-7"#, r#"1.5"#, r#"true"#, r#"[]"#] {
            let json = format!(r#"{{"nickname":"Alice","pttHotkey":{raw_ptt}}}"#);
            let ui: UiSettings = serde_json::from_str(&json).unwrap();
            assert_eq!(ui.nickname, "Alice");
            assert_eq!(ui.ptt_hotkey, None);
        }

        let valid: UiSettings =
            serde_json::from_str(r#"{"nickname":"Alice","pttHotkey":42}"#).unwrap();
        assert_eq!(valid.ptt_hotkey, Some(42));
    }

    #[test]
    fn ui_settings_round_trips_mouse_side_button_synthetic_key_ids() {
        const MOUSE_4_KEY_ID: i64 = 0x7F00_0004;
        const MOUSE_5_KEY_ID: i64 = 0x7F00_0005;

        let mut parsed: UiSettings = serde_json::from_str(
            r#"{
                "hotkeys": {
                    "pushToTalk": {"keyId": 2130706436, "modifiers": 3},
                    "toggleMic": {"keyId": 2130706437, "modifiers": 1}
                }
            }"#,
        )
        .unwrap();
        parsed.normalize_hotkeys();
        assert_eq!(
            parsed.hotkeys.get("pushToTalk"),
            Some(&HotkeyBinding {
                key_id: MOUSE_4_KEY_ID,
                modifiers: 0,
            })
        );
        assert_eq!(
            parsed.hotkeys.get("toggleMic"),
            Some(&HotkeyBinding {
                key_id: MOUSE_5_KEY_ID,
                modifiers: 1,
            })
        );
        assert_eq!(parsed.ptt_hotkey, Some(MOUSE_4_KEY_ID));

        let encoded = serde_json::to_string(&parsed).unwrap();
        let reloaded: UiSettings = serde_json::from_str(&encoded).unwrap();
        assert_eq!(reloaded.hotkeys, parsed.hotkeys);
        assert_eq!(reloaded.ptt_hotkey, Some(MOUSE_4_KEY_ID));
    }

    #[test]
    fn ui_settings_close_to_tray_defaults_to_true_and_round_trips_camel_case() {
        assert!(UiSettings::default().close_to_tray);

        let legacy: UiSettings = serde_json::from_str(r#"{"nickname":"Alice"}"#).unwrap();
        assert!(legacy.close_to_tray);

        let disabled: UiSettings =
            serde_json::from_str(r#"{"nickname":"Alice","closeToTray":false}"#).unwrap();
        assert!(!disabled.close_to_tray);

        let encoded = serde_json::to_value(&disabled).unwrap();
        assert_eq!(encoded["closeToTray"], false);

        let reloaded: UiSettings = serde_json::from_value(encoded).unwrap();
        assert!(!reloaded.close_to_tray);
    }

    #[test]
    fn audio_settings_member_audio_lru_and_default_eviction_and_sound_cues_normalization() {
        use super::MAX_REMEMBERED_MEMBER_AUDIO;

        let mut audio = AudioSettings::default();
        assert_eq!(audio.sound_cues.volume_percent, 100);
        assert!(audio.sound_cues.enabled);
        assert!(audio.sound_cues.events.connection);
        assert!(audio.sound_cues.events.channel);
        assert!(audio.sound_cues.events.poke);
        assert!(audio.sound_cues.events.direct_message);
        assert!(audio.sound_cues.events.microphone);
        assert!(audio.sound_cues.events.speaker);
        assert!(audio.sound_cues.events.screen_share);

        // Blank UID ignored.
        AudioSettings::upsert_member_audio(&mut audio.member_audio, "   ", 50, true);
        assert!(audio.member_audio.is_empty());

        for idx in 0..(MAX_REMEMBERED_MEMBER_AUDIO + 5) {
            AudioSettings::upsert_member_audio(
                &mut audio.member_audio,
                &format!("u-{idx}"),
                25,
                false,
            );
        }
        assert_eq!(audio.member_audio.len(), MAX_REMEMBERED_MEMBER_AUDIO);
        assert!(AudioSettings::lookup_member_audio(&audio.member_audio, "u-0").is_default());
        assert!(AudioSettings::lookup_member_audio(&audio.member_audio, "u-4").is_default());
        assert_eq!(
            AudioSettings::lookup_member_audio(&audio.member_audio, "u-5").volume_offset_percent,
            25
        );

        // Updating u-5 refreshes its recency and clamps offset; default evicts.
        AudioSettings::upsert_member_audio(&mut audio.member_audio, "u-5", 180, true);
        AudioSettings::upsert_member_audio(&mut audio.member_audio, "u-extra", -150, false);
        let u5 = AudioSettings::lookup_member_audio(&audio.member_audio, "u-5");
        assert_eq!(u5.volume_offset_percent, 100);
        assert!(u5.muted);
        assert!(AudioSettings::lookup_member_audio(&audio.member_audio, "u-6").is_default());
        assert_eq!(
            AudioSettings::lookup_member_audio(&audio.member_audio, "u-extra")
                .volume_offset_percent,
            -100
        );

        AudioSettings::upsert_member_audio(&mut audio.member_audio, "u-5", 0, false);
        assert!(AudioSettings::lookup_member_audio(&audio.member_audio, "u-5").is_default());

        // Sound cues normalization clamps volume and drops unknown/unsafe entries.
        audio.sound_cues.volume_percent = 150;
        audio
            .sound_cues
            .custom_files
            .insert("poke".into(), "poke.ogg".into());
        audio
            .sound_cues
            .custom_files
            .insert("ptt_start".into(), "ptt.ogg".into());
        audio
            .sound_cues
            .custom_files
            .insert("connect".into(), "../evil.ogg".into());
        audio.normalize_sound_cues();
        assert_eq!(audio.sound_cues.volume_percent, 100);
        assert_eq!(audio.sound_cues.custom_files.len(), 1);
        assert_eq!(
            audio
                .sound_cues
                .custom_files
                .get("poke")
                .map(String::as_str),
            Some("poke.ogg")
        );
    }

    #[test]
    fn ui_settings_collapsed_channels_round_trip_and_sanitize_malformed_entries() {
        let parsed: UiSettings = serde_json::from_str(
            r#"{
                "collapsedChannels": {
                    "srv-a:9987": [10, 0, 5, 10, -2, "bad"],
                    "   ": [1, 2],
                    "srv-empty": [0, -1],
                    "srv-bad": "not-an-array"
                }
            }"#,
        )
        .unwrap();
        assert_eq!(parsed.collapsed_channels.len(), 1);
        assert_eq!(
            parsed.collapsed_channels.get("srv-a:9987"),
            Some(&vec![5, 10])
        );

        let encoded = serde_json::to_value(&parsed).unwrap();
        assert_eq!(
            encoded["collapsedChannels"]["srv-a:9987"],
            serde_json::json!([5, 10])
        );

        let reloaded: UiSettings = serde_json::from_value(encoded).unwrap();
        assert_eq!(reloaded.collapsed_channels, parsed.collapsed_channels);
    }

    #[test]
    fn ui_settings_show_server_query_clients_defaults_false_and_backfills_legacy_json() {
        assert!(!UiSettings::default().show_server_query_clients);

        let legacy: UiSettings = serde_json::from_str(r#"{"nickname":"Alice"}"#).unwrap();
        assert!(!legacy.show_server_query_clients);

        let enabled: UiSettings =
            serde_json::from_str(r#"{"showServerQueryClients":true}"#).unwrap();
        assert!(enabled.show_server_query_clients);
        let encoded = serde_json::to_value(&enabled).unwrap();
        assert_eq!(encoded["showServerQueryClients"], serde_json::json!(true));
    }
}
