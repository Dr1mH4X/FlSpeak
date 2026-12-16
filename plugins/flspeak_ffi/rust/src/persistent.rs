//! 桌面常驻持久化会话槽、无头托盘镜像与瞬态 UI 上下文缓存。
//!
//! 当桌面窗口隐藏至系统托盘并卸载 Flutter 引擎时，本模块继续持有唯一的
//! `Arc<SessionHandle>`，维护轻量的状态镜像以供原生托盘零阻塞读取，并在引擎
//! 重建时通过单次 `hydrate` 往返将会话状态与瞬态 UI 上下文交回 Dart。

use std::ffi::c_void;
use std::path::{Component, Path, PathBuf};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex, MutexGuard, RwLock, RwLockReadGuard, RwLockWriteGuard};
use std::time::Duration;

use flutter_rust_bridge::BaseAsyncRuntime;
use serde::Serialize;
use server::ServerProfile;
use session::{
    ChannelView, HeadlessHotkeyAction, HeadlessTrayAction, SessionEvent, SessionHandle,
    SessionHydrationSnapshot, SessionOptions, SessionState, SettingsManager, VoiceStateView,
};
use tokio::sync::{broadcast, oneshot};

use crate::api::session::{CoreError, UiTransientContextView};

/// 持久化文字草稿上限，与前端 `WorkspaceChatDraftsController` 保持一致。
pub(crate) const MAX_TEXT_DRAFTS: usize = 32;

const HEADLESS_SHUTDOWN_TIMEOUT: Duration = Duration::from_secs(6);

struct PersistentSlot {
    store_path: PathBuf,
    handle: Arc<SessionHandle>,
    mirror_cancel: Option<oneshot::Sender<()>>,
}

/// 引擎卸载期间在 Rust 侧暂存的纯前端瞬态上下文（不含任何图片字节）。
pub(crate) struct UiTransientContextData(pub(crate) UiTransientContextView);

/// 无头托盘菜单渲染所需的轻量会话镜像，仅由事件镜像与 `hydrate` 更新。
#[derive(Debug, Clone)]
pub(crate) struct HeadlessMirror {
    pub(crate) connection_epoch: u64,
    pub(crate) state: SessionState,
    pub(crate) active_server_id: Option<String>,
    pub(crate) servers: Vec<ServerProfile>,
    pub(crate) channels: Vec<ChannelView>,
    pub(crate) voice: VoiceStateView,
}

impl HeadlessMirror {
    const fn new() -> Self {
        Self {
            connection_epoch: 0,
            state: SessionState::Disconnected,
            active_server_id: None,
            servers: Vec::new(),
            channels: Vec::new(),
            voice: VoiceStateView {
                muted: false,
                deafened: false,
                away: false,
                ptt_mode: false,
                ptt_active: false,
                input_ready: false,
                output_ready: false,
                message: None,
                testing_mic: false,
                mic_gain_db: 0,
            },
        }
    }
}

#[derive(PartialEq, Eq)]
struct TrayProjection {
    state: SessionState,
    active_server_id: Option<String>,
    server_identity: Option<(String, String, u16)>,
    channel_label: Option<String>,
    muted: bool,
    deafened: bool,
    away: bool,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct TraySnapshotPayload {
    tooltip: String,
    icon_state: &'static str,
    items: Vec<TrayMenuItemPayload>,
}

#[derive(Serialize)]
struct TrayMenuItemPayload {
    id: &'static str,
    label: String,
    enabled: bool,
    separator: bool,
}

type TrayCallbackFn = extern "C" fn(*mut c_void);

struct HeadlessTransitionState {
    epoch: u64,
    cancel: Option<oneshot::Sender<()>>,
}

static PERSISTENT_SESSION: Mutex<Option<PersistentSlot>> = Mutex::new(None);
static UI_TRANSIENT_CONTEXT: Mutex<Option<UiTransientContextData>> = Mutex::new(None);
static HEADLESS_STATE: RwLock<HeadlessMirror> = RwLock::new(HeadlessMirror::new());
static HEADLESS_ACTIVE: AtomicBool = AtomicBool::new(false);
static HEADLESS_TRANSITION: Mutex<HeadlessTransitionState> = Mutex::new(HeadlessTransitionState {
    epoch: 0,
    cancel: None,
});
static PERSISTENT_VIEW_EVENTS_CANCEL: Mutex<Option<tokio::sync::watch::Sender<bool>>> =
    Mutex::new(None);
static TRAY_CALLBACK: Mutex<Option<(TrayCallbackFn, usize)>> = Mutex::new(None);

fn lock_slot() -> MutexGuard<'static, Option<PersistentSlot>> {
    PERSISTENT_SESSION
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner())
}

fn lock_ui_context() -> MutexGuard<'static, Option<UiTransientContextData>> {
    UI_TRANSIENT_CONTEXT
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner())
}

fn lock_tray_callback() -> MutexGuard<'static, Option<(TrayCallbackFn, usize)>> {
    TRAY_CALLBACK
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner())
}

fn lock_headless_transition() -> MutexGuard<'static, HeadlessTransitionState> {
    HEADLESS_TRANSITION
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner())
}

fn lock_view_events_cancel() -> MutexGuard<'static, Option<tokio::sync::watch::Sender<bool>>> {
    PERSISTENT_VIEW_EVENTS_CANCEL
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner())
}

pub(crate) fn register_view_events_cancel(tx: tokio::sync::watch::Sender<bool>) {
    let mut guard = lock_view_events_cancel();
    if let Some(prev) = guard.replace(tx) {
        let _ = prev.send(true);
    }
}

pub(crate) fn cancel_view_events() {
    let prev = lock_view_events_cancel().take();
    if let Some(tx) = prev {
        let _ = tx.send(true);
    }
}

fn cancel_headless_transition_locked(transition: &mut HeadlessTransitionState) {
    transition.epoch = transition.epoch.wrapping_add(1);
    if let Some(cancel) = transition.cancel.take() {
        let _ = cancel.send(());
    }
}

fn read_headless() -> RwLockReadGuard<'static, HeadlessMirror> {
    HEADLESS_STATE
        .read()
        .unwrap_or_else(|poisoned| poisoned.into_inner())
}

fn write_headless() -> RwLockWriteGuard<'static, HeadlessMirror> {
    HEADLESS_STATE
        .write()
        .unwrap_or_else(|poisoned| poisoned.into_inner())
}

fn normalize_store_path(path: &Path) -> PathBuf {
    if let Ok(canon) = std::fs::canonicalize(path) {
        return canon;
    }
    if let (Some(parent), Some(name)) = (path.parent(), path.file_name())
        && !parent.as_os_str().is_empty()
        && let Ok(canon_parent) = std::fs::canonicalize(parent)
    {
        return canon_parent.join(name);
    }
    let mut normalized = PathBuf::new();
    for component in path.components() {
        match component {
            Component::CurDir => {}
            Component::ParentDir => {
                if !normalized.pop() {
                    normalized.push(component.as_os_str());
                }
            }
            other => normalized.push(other.as_os_str()),
        }
    }
    normalized
}

fn reset_headless_state() {
    *write_headless() = HeadlessMirror::new();
}

pub(crate) fn has_persistent_session() -> bool {
    let guard = lock_slot();
    guard.as_ref().is_some_and(|slot| !slot.handle.is_closed())
}

pub(crate) fn attach_or_init(
    store_path: PathBuf,
    audio_enabled: bool,
) -> Result<Arc<SessionHandle>, CoreError> {
    let normalized = normalize_store_path(&store_path);
    let mut guard = lock_slot();
    if let Some(existing) = guard.as_ref() {
        if existing.store_path != normalized {
            tracing::warn!(
                target: "headless",
                existing_path = %existing.store_path.display(),
                requested_path = %normalized.display(),
                "persistent session store path mismatch"
            );
            return Err(CoreError::Internal {
                message: format!(
                    "persistent session already initialized for a different store path: {}",
                    existing.store_path.display()
                ),
            });
        }
        if !existing.handle.is_closed() {
            let mut transition = lock_headless_transition();
            cancel_headless_transition_locked(&mut transition);
            HEADLESS_ACTIVE.store(false, Ordering::Release);
            tracing::info!(
                target: "headless",
                reattached = true,
                "persistent session attached"
            );
            return Ok(Arc::clone(&existing.handle));
        }
    }

    if let Some(mut stale) = guard.take()
        && let Some(cancel) = stale.mirror_cancel.take()
    {
        let _ = cancel.send(());
    }
    reset_headless_state();
    *lock_ui_context() = None;

    let handle = Arc::new(SessionHandle::spawn_with_options(
        store_path,
        SessionOptions {
            audio: audio_enabled,
            ..SessionOptions::default()
        },
    )?);
    let subscription = handle.subscribe_events();
    let (mirror_cancel_tx, mirror_cancel_rx) = oneshot::channel();
    let mirror_handle = Arc::clone(&handle);
    crate::api::FLUTTER_RUST_BRIDGE_HANDLER
        .async_runtime()
        .spawn(run_headless_mirror(
            mirror_handle,
            subscription,
            mirror_cancel_rx,
        ));

    *guard = Some(PersistentSlot {
        store_path: normalized,
        handle: Arc::clone(&handle),
        mirror_cancel: Some(mirror_cancel_tx),
    });
    tracing::info!(
        target: "headless",
        reattached = false,
        audio_enabled,
        "persistent session initialized"
    );
    Ok(handle)
}

pub(crate) fn note_connecting_server(handle: &Arc<SessionHandle>, server_id: &str) {
    let is_persistent = {
        let guard = lock_slot();
        guard
            .as_ref()
            .is_some_and(|slot| Arc::ptr_eq(&slot.handle, handle))
    };
    if !is_persistent {
        return;
    }
    let mut mirror = write_headless();
    if mirror.active_server_id.is_none() || matches!(mirror.state, SessionState::Disconnected) {
        mirror.active_server_id = Some(server_id.to_string());
    }
}

pub(crate) fn save_ui_context(mut context: UiTransientContextView) {
    if context.text_drafts.len() > MAX_TEXT_DRAFTS {
        let excess = context.text_drafts.len() - MAX_TEXT_DRAFTS;
        context.text_drafts.drain(..excess);
    }
    *lock_ui_context() = Some(UiTransientContextData(context));
}

pub(crate) fn take_ui_context() -> Option<UiTransientContextView> {
    lock_ui_context().take().map(|data| data.0)
}

pub(crate) fn set_tray_callback(cb: Option<TrayCallbackFn>, user_data: *mut c_void) {
    let mut guard = lock_tray_callback();
    *guard = cb.map(|func| (func, user_data as usize));
}

pub(crate) fn set_headless_active(active: bool) {
    let (epoch, cancel_rx, handle) = {
        let mut transition = lock_headless_transition();
        cancel_headless_transition_locked(&mut transition);
        let was_active = HEADLESS_ACTIVE.swap(active, Ordering::AcqRel);
        if !active {
            if was_active {
                tracing::info!(target: "headless", "headless mode exited, waking session");
            }
            return;
        }
        cancel_view_events();
        let handle = {
            let guard = lock_slot();
            guard.as_ref().map(|slot| Arc::clone(&slot.handle))
        };
        let Some(handle) = handle else {
            return;
        };
        let (cancel_tx, cancel_rx) = oneshot::channel();
        transition.cancel = Some(cancel_tx);
        tracing::info!(target: "headless", "headless mode entered, scheduling deep sleep");
        (transition.epoch, cancel_rx, handle)
    };
    crate::api::FLUTTER_RUST_BRIDGE_HANDLER
        .async_runtime()
        .spawn(run_headless_sleep_transition(handle, epoch, cancel_rx));
}

async fn run_headless_sleep_transition(
    handle: Arc<SessionHandle>,
    epoch: u64,
    mut cancel_rx: oneshot::Receiver<()>,
) {
    if cancel_rx.try_recv().is_ok() {
        return;
    }
    let sleep_rx = {
        let transition = lock_headless_transition();
        if transition.epoch != epoch || !HEADLESS_ACTIVE.load(Ordering::Acquire) {
            return;
        }
        handle.enqueue_power_mode(session::PowerMode::DeepSleep)
    };
    let Ok(sleep_rx) = sleep_rx else {
        return;
    };
    tokio::select! {
        biased;
        _ = &mut cancel_rx => return,
        _ = sleep_rx => {}
    }
    {
        let transition = lock_headless_transition();
        if transition.epoch != epoch || !HEADLESS_ACTIVE.load(Ordering::Acquire) {
            return;
        }
    }
    tracing::info!(target: "headless", "session entered deep sleep");
    tokio::select! {
        biased;
        _ = &mut cancel_rx => {}
        snap = handle.hydrate() => {
            let still_current = {
                let transition = lock_headless_transition();
                transition.epoch == epoch && HEADLESS_ACTIVE.load(Ordering::Acquire)
            };
            if still_current
                && let Ok(snapshot) = snap
                && apply_hydration_to_headless(&snapshot, true)
            {
                notify_tray_changed_if_headless();
            }
        }
    }
}

/// 持久化会话的前端功耗模式切换：与无头休眠任务共享同一串行入队闸门，
/// 确保快速隐藏/唤醒时旧的 DeepSleep 任务不会排在新的前台模式之后覆写状态。
pub(crate) async fn set_power_mode(
    handle: &Arc<SessionHandle>,
    mode: session::PowerMode,
) -> Result<(), session::SessionError> {
    let rx = {
        let mut transition = lock_headless_transition();
        if mode != session::PowerMode::DeepSleep {
            cancel_headless_transition_locked(&mut transition);
            HEADLESS_ACTIVE.store(false, Ordering::Release);
        }
        handle.enqueue_power_mode(mode)?
    };
    rx.await.map_err(|_| session::SessionError::Closed)?
}

pub(crate) fn notify_tray_changed_if_headless() {
    if !HEADLESS_ACTIVE.load(Ordering::Acquire) {
        return;
    }
    let callback = *lock_tray_callback();
    if let Some((cb, user_data)) = callback {
        cb(user_data as *mut c_void);
    }
}

pub(crate) fn dispatch_headless_hotkey(action: HeadlessHotkeyAction, pressed: bool) -> bool {
    let handle = {
        let guard = lock_slot();
        guard.as_ref().map(|slot| Arc::clone(&slot.handle))
    };
    let Some(handle) = handle else {
        return false;
    };
    handle.dispatch_headless_hotkey(action, pressed)
}

pub(crate) fn dispatch_headless_tray_action(action: HeadlessTrayAction) -> bool {
    let handle = {
        let guard = lock_slot();
        guard.as_ref().map(|slot| Arc::clone(&slot.handle))
    };
    let Some(handle) = handle else {
        return false;
    };
    handle.dispatch_headless_tray_action(action)
}

pub(crate) async fn shutdown_persistent_session_async() {
    {
        let mut transition = lock_headless_transition();
        cancel_headless_transition_locked(&mut transition);
        HEADLESS_ACTIVE.store(false, Ordering::Release);
    }
    cancel_view_events();
    *lock_tray_callback() = None;
    *lock_ui_context() = None;
    let slot = lock_slot().take();
    reset_headless_state();
    if let Some(mut slot) = slot {
        if let Some(cancel) = slot.mirror_cancel.take() {
            let _ = cancel.send(());
        }
        let mut subscription = slot.handle.subscribe();
        let _ = slot.handle.shutdown().await;
        drop(slot);
        // 等待 actor 完成断连清理并关闭订阅通道，避免与即将退出的进程竞争。
        loop {
            match subscription.recv().await {
                Err(broadcast::error::RecvError::Closed) => break,
                Err(broadcast::error::RecvError::Lagged(_)) | Ok(_) => {}
            }
        }
    }
}

fn run_shutdown_with_timeout_on_frb_runtime() -> bool {
    let runtime = crate::api::FLUTTER_RUST_BRIDGE_HANDLER.async_runtime();
    runtime.0.block_on(async {
        let completed = tokio::time::timeout(
            HEADLESS_SHUTDOWN_TIMEOUT,
            shutdown_persistent_session_async(),
        )
        .await
        .is_ok();
        if !completed {
            tracing::warn!(
                target: "headless",
                completed,
                timeout_secs = HEADLESS_SHUTDOWN_TIMEOUT.as_secs(),
                "persistent session shutdown timed out"
            );
        }
        completed
    })
}

pub(crate) fn shutdown_persistent_session_blocking() -> bool {
    tracing::info!(target: "headless", "headless shutdown requested");
    let completed = if tokio::runtime::Handle::try_current().is_err() {
        run_shutdown_with_timeout_on_frb_runtime()
    } else {
        // 测试或异步上下文内避免在当前 Tokio worker 上直接调用 block_on。
        std::thread::spawn(run_shutdown_with_timeout_on_frb_runtime)
            .join()
            .unwrap_or(false)
    };
    session::logging::shutdown();
    completed
}

async fn run_headless_mirror(
    handle: Arc<SessionHandle>,
    mut subscription: broadcast::Receiver<SessionEvent>,
    mut cancel_rx: oneshot::Receiver<()>,
) {
    tokio::select! {
        biased;
        _ = &mut cancel_rx => {}
        snap = handle.hydrate() => {
            if let Ok(snapshot) = snap && apply_hydration_to_headless(&snapshot, true) {
                notify_tray_changed_if_headless();
            }
        }
    }

    loop {
        tokio::select! {
            biased;
            _ = &mut cancel_rx => break,
            recv = subscription.recv() => match recv {
                Ok(event) => {
                    let needs_hydrate_backfill = matches!(
                        &event,
                        SessionEvent::State {
                            state: SessionState::Connected { .. },
                            ..
                        }
                    ) && read_headless().active_server_id.is_none();
                    if apply_event_to_headless(event) {
                        notify_tray_changed_if_headless();
                    }
                    if needs_hydrate_backfill {
                        spawn_mirror_hydrate(Arc::clone(&handle), false);
                    }
                }
                Err(broadcast::error::RecvError::Lagged(skipped)) => {
                    tracing::warn!(
                        target: "headless",
                        skipped,
                        "headless mirror lagged, backfilling from hydrate"
                    );
                    spawn_mirror_hydrate(Arc::clone(&handle), true);
                }
                Err(broadcast::error::RecvError::Closed) => break,
            }
        }
    }
}

fn spawn_mirror_hydrate(handle: Arc<SessionHandle>, force_overwrite: bool) {
    crate::api::FLUTTER_RUST_BRIDGE_HANDLER
        .async_runtime()
        .spawn(async move {
            if let Ok(snapshot) = handle.hydrate().await
                && apply_hydration_to_headless(&snapshot, force_overwrite)
            {
                notify_tray_changed_if_headless();
            }
        });
}

fn projection(mirror: &HeadlessMirror) -> TrayProjection {
    let server_identity = mirror
        .active_server_id
        .as_ref()
        .and_then(|id| mirror.servers.iter().find(|s| &s.id == id))
        .map(|s| (s.label.clone(), s.host.clone(), s.port));
    let channel_label = match mirror.state {
        SessionState::Connected { channel_id, .. } if channel_id != 0 => mirror
            .channels
            .iter()
            .find(|c| c.id == channel_id)
            .map(|c| channel_display_name(c.id, &c.name)),
        _ => None,
    };
    TrayProjection {
        state: mirror.state.clone(),
        active_server_id: mirror.active_server_id.clone(),
        server_identity,
        channel_label,
        muted: mirror.voice.muted,
        deafened: mirror.voice.deafened,
        away: mirror.voice.away,
    }
}

fn apply_hydration_to_headless(snapshot: &SessionHydrationSnapshot, force_overwrite: bool) -> bool {
    let mut guard = write_headless();
    if snapshot.connection_epoch < guard.connection_epoch {
        return false;
    }
    let before = projection(&guard);
    if snapshot.connection_epoch > guard.connection_epoch || force_overwrite {
        guard.connection_epoch = snapshot.connection_epoch;
        guard.state = snapshot.state.clone();
        guard.active_server_id = snapshot.active_server_id.clone();
        guard.servers = snapshot.servers.clone();
        guard.channels = snapshot.channels.clone();
        guard.voice = snapshot.voice.clone();
    } else {
        if snapshot.active_server_id.is_some() {
            guard.active_server_id = snapshot.active_server_id.clone();
        }
        guard.servers = snapshot.servers.clone();
        if guard.channels.is_empty() && !snapshot.channels.is_empty() {
            guard.channels = snapshot.channels.clone();
        }
    }
    let after = projection(&guard);
    before != after
}

fn apply_event_to_headless(event: SessionEvent) -> bool {
    match event {
        SessionEvent::State {
            state,
            connection_epoch,
        } => {
            let mut guard = write_headless();
            if connection_epoch < guard.connection_epoch {
                return false;
            }
            let before = projection(&guard);
            guard.connection_epoch = connection_epoch;
            if matches!(state, SessionState::Disconnected) {
                guard.active_server_id = None;
                guard.channels.clear();
                guard.channels.shrink_to_fit();
            }
            guard.state = state;
            before != projection(&guard)
        }
        SessionEvent::Servers(servers) => {
            let mut guard = write_headless();
            if guard.servers == servers {
                return false;
            }
            let before = projection(&guard);
            guard.servers = servers;
            before != projection(&guard)
        }
        SessionEvent::Snapshot { channels, .. } | SessionEvent::Channels { channels } => {
            let mut guard = write_headless();
            if guard.channels == channels {
                return false;
            }
            let before = projection(&guard);
            guard.channels = channels;
            before != projection(&guard)
        }
        SessionEvent::Voice(voice) => {
            let mut guard = write_headless();
            let changed = (guard.voice.muted, guard.voice.deafened, guard.voice.away)
                != (voice.muted, voice.deafened, voice.away);
            guard.voice = voice;
            changed
        }
        _ => false,
    }
}

/// 剥离 TeamSpeak `[?spacer#]` 前缀，空文本时回退频道 ID（对齐 `lib/core/channel_display.dart`）。
pub(crate) fn channel_display_name(channel_id: u64, raw_name: &str) -> String {
    let stripped = strip_channel_spacer_prefixes(raw_name).unwrap_or(raw_name);
    if stripped.is_empty() {
        channel_id.to_string()
    } else {
        stripped.to_string()
    }
}

fn strip_channel_spacer_prefixes(name: &str) -> Option<&str> {
    let mut rest = name;
    let mut matched_any = false;
    while let Some(after_open) = rest.strip_prefix('[') {
        let mut bytes = after_open.as_bytes();
        if let Some(&first) = bytes.first()
            && matches!(first.to_ascii_lowercase(), b'c' | b'l' | b'r' | b'*')
        {
            bytes = &bytes[1..];
        }
        if !bytes
            .get(..6)
            .is_some_and(|prefix| prefix.eq_ignore_ascii_case(b"spacer"))
        {
            break;
        }
        bytes = &bytes[6..];
        let digit_len = bytes.iter().take_while(|b| b.is_ascii_digit()).count();
        bytes = &bytes[digit_len..];
        let Some((&b']', tail)) = bytes.split_first() else {
            break;
        };
        // `tail` 紧邻 ASCII `]` 之后，必然落在 UTF-8 字符边界上。
        let tail_offset = after_open.len() - tail.len();
        let after_close = &after_open[tail_offset..];
        matched_any = true;
        rest = after_close.trim_start();
    }
    matched_any.then(|| rest.trim())
}

fn resolve_server_name(mirror: &HeadlessMirror) -> String {
    let Some(active_id) = mirror.active_server_id.as_ref() else {
        return "FlSpeak".to_string();
    };
    let Some(server) = mirror.servers.iter().find(|s| &s.id == active_id) else {
        return "FlSpeak".to_string();
    };
    let label = server.label.trim();
    if !label.is_empty() {
        return label.to_string();
    }
    let host = server.host.trim();
    if host.is_empty() {
        return "FlSpeak".to_string();
    }
    if host.contains(':') {
        format!("[{host}]:{}", server.port)
    } else {
        format!("{host}:{}", server.port)
    }
}

fn resolve_icon_state(mirror: &HeadlessMirror) -> &'static str {
    let active = matches!(
        mirror.state,
        SessionState::Connected { .. } | SessionState::Reconnecting { .. }
    );
    if !active {
        return "disconnected";
    }
    if mirror.voice.away {
        "away"
    } else if mirror.voice.deafened {
        "deafened"
    } else if mirror.voice.muted {
        "muted"
    } else {
        "online"
    }
}

fn menu_separator() -> TrayMenuItemPayload {
    TrayMenuItemPayload {
        id: "",
        label: String::new(),
        enabled: false,
        separator: true,
    }
}

pub(crate) fn build_headless_tray_snapshot_json(system_locale: &str) -> String {
    let configured_locale = SettingsManager::with(|s| s.ui.locale.clone())
        .ok()
        .flatten();
    let mirror = read_headless().clone();
    build_headless_tray_snapshot_json_with(&mirror, configured_locale.as_deref(), system_locale)
}

pub(crate) fn build_headless_tray_snapshot_json_with(
    mirror: &HeadlessMirror,
    configured_locale: Option<&str>,
    system_locale: &str,
) -> String {
    let effective_locale = configured_locale
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .unwrap_or_else(|| system_locale.trim());
    let is_zh = effective_locale.to_ascii_lowercase().starts_with("zh");

    let icon_state = resolve_icon_state(mirror);
    let connected = matches!(mirror.state, SessionState::Connected { .. });
    let reconnecting = matches!(mirror.state, SessionState::Reconnecting { .. });
    let active = connected || reconnecting;

    let show_window_label = if is_zh {
        // language-check: allow external-data
        "显示 FlSpeak"
    } else {
        "Show FlSpeak"
    };
    let quit_label = if is_zh {
        // language-check: allow external-data
        "退出"
    } else {
        "Quit"
    };

    if !active {
        let payload = TraySnapshotPayload {
            tooltip: "FlSpeak".to_string(),
            icon_state,
            items: vec![
                TrayMenuItemPayload {
                    id: "showWindow",
                    label: show_window_label.to_string(),
                    enabled: true,
                    separator: false,
                },
                menu_separator(),
                TrayMenuItemPayload {
                    id: "quit",
                    label: quit_label.to_string(),
                    enabled: true,
                    separator: false,
                },
            ],
        };
        return serde_json::to_string(&payload).unwrap_or_else(|_| {
            r#"{"tooltip":"FlSpeak","iconState":"disconnected","items":[]}"#.to_string()
        });
    }

    let server_name = resolve_server_name(mirror);
    let channel_name = match mirror.state {
        SessionState::Connected { channel_id, .. } if channel_id != 0 => mirror
            .channels
            .iter()
            .find(|c| c.id == channel_id)
            .map(|c| channel_display_name(c.id, &c.name)),
        _ => None,
    };

    let status_label = if reconnecting {
        if is_zh {
            // language-check: allow external-data
            format!("{server_name} · 正在重连…")
        } else {
            format!("{server_name} · Reconnecting…")
        }
    } else if let Some(ch) = channel_name.filter(|s| !s.is_empty()) {
        format!("{server_name} · {ch}")
    } else {
        server_name.clone()
    };

    let toggle_mic_label = match (is_zh, mirror.voice.muted) {
        // language-check: allow external-data
        (true, true) => "开启麦克风",
        // language-check: allow external-data
        (true, false) => "关闭麦克风",
        (false, true) => "Unmute Mic",
        (false, false) => "Mute Mic",
    };
    let toggle_speaker_label = match (is_zh, mirror.voice.deafened) {
        // language-check: allow external-data
        (true, true) => "开启扬声器",
        // language-check: allow external-data
        (true, false) => "关闭扬声器",
        (false, true) => "Unmute Speaker",
        (false, false) => "Mute Speaker",
    };
    let toggle_away_label = match (is_zh, mirror.voice.away) {
        // language-check: allow external-data
        (true, true) => "取消离开",
        // language-check: allow external-data
        (true, false) => "标记离开",
        (false, true) => "Unset Away",
        (false, false) => "Set Away",
    };
    let disconnect_label = if is_zh {
        // language-check: allow external-data
        "断开连接"
    } else {
        "Disconnect"
    };

    let payload = TraySnapshotPayload {
        tooltip: format!("FlSpeak · {server_name}"),
        icon_state,
        items: vec![
            TrayMenuItemPayload {
                id: "showWindow",
                label: show_window_label.to_string(),
                enabled: true,
                separator: false,
            },
            menu_separator(),
            TrayMenuItemPayload {
                id: "status",
                label: status_label,
                enabled: false,
                separator: false,
            },
            TrayMenuItemPayload {
                id: "toggleMic",
                label: toggle_mic_label.to_string(),
                enabled: connected,
                separator: false,
            },
            TrayMenuItemPayload {
                id: "toggleSpeaker",
                label: toggle_speaker_label.to_string(),
                enabled: connected,
                separator: false,
            },
            TrayMenuItemPayload {
                id: "toggleAway",
                label: toggle_away_label.to_string(),
                enabled: connected,
                separator: false,
            },
            TrayMenuItemPayload {
                id: "disconnect",
                label: disconnect_label.to_string(),
                enabled: true,
                separator: false,
            },
            menu_separator(),
            TrayMenuItemPayload {
                id: "quit",
                label: quit_label.to_string(),
                enabled: true,
                separator: false,
            },
        ],
    };
    serde_json::to_string(&payload).unwrap_or_else(|_| {
        r#"{"tooltip":"FlSpeak","iconState":"disconnected","items":[]}"#.to_string()
    })
}

#[cfg(test)]
pub(crate) static TEST_PERSISTENT_LOCK: tokio::sync::Mutex<()> = tokio::sync::Mutex::const_new(());

#[cfg(test)]
pub(crate) fn set_headless_mirror_for_test(mirror: HeadlessMirror) {
    *write_headless() = mirror;
}

#[cfg(test)]
mod tests {
    use super::*;

    fn test_server(id: &str, label: &str, host: &str, port: u16) -> ServerProfile {
        ServerProfile {
            id: id.into(),
            label: label.into(),
            host: host.into(),
            port,
            ..ServerProfile::default()
        }
    }

    fn test_channel(id: u64, name: &str) -> ChannelView {
        ChannelView {
            icon_id: None,
            id,
            parent_id: 0,
            order: Some(0),
            name: name.into(),
            description: String::new(),
            max_clients: None,
            max_clients_limited: None,
            password_protected: None,
        }
    }

    #[test]
    fn tray_snapshot_json_formats_disconnected_and_five_icon_states_in_en_and_zh() {
        let disconnected = HeadlessMirror::new();
        let en_disconnected: serde_json::Value = serde_json::from_str(
            &build_headless_tray_snapshot_json_with(&disconnected, None, "en-US"),
        )
        .unwrap();
        assert_eq!(en_disconnected["tooltip"], "FlSpeak");
        assert_eq!(en_disconnected["iconState"], "disconnected");
        assert_eq!(en_disconnected["items"].as_array().unwrap().len(), 3);
        assert_eq!(en_disconnected["items"][0]["id"], "showWindow");
        assert_eq!(en_disconnected["items"][0]["label"], "Show FlSpeak");
        assert_eq!(en_disconnected["items"][1]["separator"], true);
        assert_eq!(en_disconnected["items"][2]["id"], "quit");
        assert_eq!(en_disconnected["items"][2]["label"], "Quit");

        let zh_disconnected: serde_json::Value = serde_json::from_str(
            &build_headless_tray_snapshot_json_with(&disconnected, Some("zh"), "en-US"),
        )
        .unwrap();
        // language-check: allow external-data
        assert_eq!(zh_disconnected["items"][0]["label"], "显示 FlSpeak");
        // language-check: allow external-data
        assert_eq!(zh_disconnected["items"][2]["label"], "退出");

        // 在线态、spacer 剥离与图标优先级：away > deafened > muted > online。
        let mut connected = HeadlessMirror {
            connection_epoch: 1,
            state: SessionState::Connected {
                client_id: 3,
                channel_id: 12,
            },
            active_server_id: Some("ts.example.com:9987".into()),
            servers: vec![test_server(
                "ts.example.com:9987",
                "  Guild Hall  ",
                "ts.example.com",
                9987,
            )],
            channels: vec![
                test_channel(12, "[cspacer12] [LSPACER0]  Voice Lounge  "),
                test_channel(13, "[spacer0]"),
            ],
            voice: VoiceStateView::default(),
        };

        let online: serde_json::Value = serde_json::from_str(
            &build_headless_tray_snapshot_json_with(&connected, Some("en"), "zh-CN"),
        )
        .unwrap();
        assert_eq!(online["tooltip"], "FlSpeak · Guild Hall");
        assert_eq!(online["iconState"], "online");
        assert_eq!(online["items"][2]["id"], "status");
        assert_eq!(online["items"][2]["label"], "Guild Hall · Voice Lounge");
        assert_eq!(online["items"][2]["enabled"], false);
        assert_eq!(online["items"][3]["label"], "Mute Mic");
        assert_eq!(online["items"][3]["enabled"], true);
        assert_eq!(online["items"][4]["label"], "Mute Speaker");
        assert_eq!(online["items"][5]["label"], "Set Away");
        assert_eq!(online["items"][6]["label"], "Disconnect");
        assert_eq!(online["items"][6]["enabled"], true);

        connected.voice.muted = true;
        let muted: serde_json::Value = serde_json::from_str(
            &build_headless_tray_snapshot_json_with(&connected, None, "zh_CN.UTF-8"),
        )
        .unwrap();
        assert_eq!(muted["iconState"], "muted");
        // language-check: allow external-data
        assert_eq!(muted["items"][3]["label"], "开启麦克风");
        // language-check: allow external-data
        assert_eq!(muted["items"][4]["label"], "关闭扬声器");
        // language-check: allow external-data
        assert_eq!(muted["items"][5]["label"], "标记离开");
        // language-check: allow external-data
        assert_eq!(muted["items"][6]["label"], "断开连接");

        connected.voice.deafened = true;
        let deafened: serde_json::Value = serde_json::from_str(
            &build_headless_tray_snapshot_json_with(&connected, None, "zh-CN"),
        )
        .unwrap();
        assert_eq!(deafened["iconState"], "deafened");
        // language-check: allow external-data
        assert_eq!(deafened["items"][4]["label"], "开启扬声器");

        connected.voice.away = true;
        connected.state = SessionState::Connected {
            client_id: 3,
            channel_id: 13,
        };
        let away: serde_json::Value = serde_json::from_str(
            &build_headless_tray_snapshot_json_with(&connected, None, "zh-CN"),
        )
        .unwrap();
        assert_eq!(away["iconState"], "away");
        assert_eq!(away["items"][2]["label"], "Guild Hall · 13");
        // language-check: allow external-data
        assert_eq!(away["items"][5]["label"], "取消离开");

        // 重连态保留活跃图标、禁用语音操作并保留断开按钮。
        connected.state = SessionState::Reconnecting {
            attempt: 2,
            delay_ms: 2000,
        };
        connected.active_server_id = Some("[::1]:9987".into());
        connected.servers = vec![test_server("[::1]:9987", "   ", "::1", 9987)];
        let reconnecting_zh: serde_json::Value = serde_json::from_str(
            &build_headless_tray_snapshot_json_with(&connected, None, "zh-Hans"),
        )
        .unwrap();
        assert_eq!(reconnecting_zh["tooltip"], "FlSpeak · [::1]:9987");
        assert_eq!(reconnecting_zh["iconState"], "away");
        // language-check: allow external-data
        let expected_reconnecting_zh = "[::1]:9987 · 正在重连…";
        assert_eq!(
            reconnecting_zh["items"][2]["label"],
            expected_reconnecting_zh
        );
        assert_eq!(reconnecting_zh["items"][3]["enabled"], false);
        assert_eq!(reconnecting_zh["items"][4]["enabled"], false);
        assert_eq!(reconnecting_zh["items"][5]["enabled"], false);
        assert_eq!(reconnecting_zh["items"][6]["enabled"], true);

        let reconnecting_en: serde_json::Value = serde_json::from_str(
            &build_headless_tray_snapshot_json_with(&connected, Some("en"), "zh-Hans"),
        )
        .unwrap();
        assert_eq!(
            reconnecting_en["items"][2]["label"],
            "[::1]:9987 · Reconnecting…"
        );
    }

    #[test]
    fn channel_display_name_strips_nested_spacers_without_panicking_on_utf8() {
        assert_eq!(channel_display_name(1, "[cspacer0]General"), "General");
        assert_eq!(channel_display_name(2, "[rSpacer0]."), ".");
        assert_eq!(
            channel_display_name(3, "[*spacer] [spacer2]  Talk "),
            "Talk"
        );
        assert_eq!(channel_display_name(4, "[spacer]"), "4");
        // 非 spacer 的中文前缀不能因字节切片触发 panic。
        // language-check: allow external-data
        assert_eq!(channel_display_name(5, "[c语音]大厅"), "[c语音]大厅");
    }

    #[tokio::test]
    async fn stale_headless_sleep_transition_cannot_overwrite_foreground_and_cancels_view_events() {
        let _guard = TEST_PERSISTENT_LOCK.lock().await;
        shutdown_persistent_session_async().await;
        let dir =
            std::env::temp_dir().join(format!("flspeak-persistent-race-{}", std::process::id()));
        let _ = std::fs::create_dir_all(&dir);
        let store_path = dir.join("preferences.json");
        let _ = SettingsManager::init(store_path.clone());

        let handle = attach_or_init(store_path.clone(), false).unwrap();
        set_power_mode(&handle, session::PowerMode::Foreground)
            .await
            .unwrap();

        // Register a mock persistent view event cancel channel and verify entering headless cancels it.
        let (view_tx, view_rx) = tokio::sync::watch::channel(false);
        register_view_events_cancel(view_tx);

        set_headless_active(true);
        assert!(*view_rx.borrow());

        // Capture a stale epoch before immediately waking back to foreground.
        let stale_epoch = lock_headless_transition().epoch;
        set_headless_active(false);
        set_power_mode(&handle, session::PowerMode::Foreground)
            .await
            .unwrap();

        // Run a delayed stale transition with the obsolete epoch directly: it must be a complete no-op.
        let (_stale_cancel_tx, stale_cancel_rx) = oneshot::channel();
        run_headless_sleep_transition(Arc::clone(&handle), stale_epoch, stale_cancel_rx).await;

        let snapshot = handle.hydrate().await.unwrap();
        assert_eq!(snapshot.power_mode, session::PowerMode::Foreground);

        // Rapid hide/wake bursts followed by Foreground must deterministically land in Foreground.
        for _ in 0..8 {
            set_headless_active(true);
            set_headless_active(false);
        }
        set_power_mode(&handle, session::PowerMode::Foreground)
            .await
            .unwrap();
        tokio::task::yield_now().await;
        let final_snapshot = handle.hydrate().await.unwrap();
        assert_eq!(final_snapshot.power_mode, session::PowerMode::Foreground);

        shutdown_persistent_session_async().await;
        let _ = std::fs::remove_dir_all(&dir);
    }
}
