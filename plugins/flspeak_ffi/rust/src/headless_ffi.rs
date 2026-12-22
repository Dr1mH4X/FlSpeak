//! 无头模式下的 C-ABI 导出接口，供 Windows / macOS / Linux 原生宿主动态符号解析。

use std::ffi::{CStr, CString, c_char, c_void};
use std::panic::{AssertUnwindSafe, catch_unwind};

use session::{HeadlessHotkeyAction, HeadlessTrayAction};

use crate::persistent;

unsafe fn c_str_to_str<'a>(ptr: *const c_char) -> Option<&'a str> {
    if ptr.is_null() {
        return None;
    }
    // SAFETY: 调用方保证传入非空指针指向有效的 NUL 结尾 C 字符串。
    unsafe { CStr::from_ptr(ptr) }.to_str().ok()
}

fn parse_hotkey_action(wire_id: &str) -> Option<HeadlessHotkeyAction> {
    match wire_id {
        "pushToTalk" => Some(HeadlessHotkeyAction::PushToTalk),
        "toggleMic" => Some(HeadlessHotkeyAction::ToggleMic),
        "toggleSpeaker" => Some(HeadlessHotkeyAction::ToggleSpeaker),
        "toggleAway" => Some(HeadlessHotkeyAction::ToggleAway),
        "toggleVoiceMode" => Some(HeadlessHotkeyAction::ToggleVoiceMode),
        "disconnect" => Some(HeadlessHotkeyAction::Disconnect),
        _ => None,
    }
}

fn parse_tray_action(wire_id: &str) -> Option<HeadlessTrayAction> {
    match wire_id {
        "toggleMic" => Some(HeadlessTrayAction::ToggleMic),
        "toggleSpeaker" => Some(HeadlessTrayAction::ToggleSpeaker),
        "toggleAway" => Some(HeadlessTrayAction::ToggleAway),
        "disconnect" => Some(HeadlessTrayAction::Disconnect),
        _ => None,
    }
}

/// 注册或清除原生托盘刷新回调；无头态下状态变动时以 `user_data` 唤醒宿主刷新菜单。
#[unsafe(no_mangle)]
pub extern "C" fn flspeak_headless_set_tray_callback(
    cb: Option<extern "C" fn(*mut c_void)>,
    user_data: *mut c_void,
) {
    let raw_user_data = user_data as usize;
    let _ = catch_unwind(AssertUnwindSafe(move || {
        persistent::set_tray_callback(cb, raw_user_data as *mut c_void);
    }));
}

/// 切换无头接管状态；进入无头模式时确保持久化会话处于深休眠档位。
#[unsafe(no_mangle)]
pub extern "C" fn flspeak_headless_set_active(active: bool) {
    let _ = catch_unwind(AssertUnwindSafe(move || {
        persistent::set_headless_active(active);
    }));
}

/// 零阻塞生成托盘菜单与状态 JSON；返回指针须交由 `flspeak_headless_free_string` 释放。
#[unsafe(no_mangle)]
pub extern "C" fn flspeak_headless_get_tray_snapshot_json(
    system_locale_utf8: *const c_char,
) -> *mut c_char {
    let raw_locale = system_locale_utf8 as usize;
    catch_unwind(AssertUnwindSafe(move || {
        // SAFETY: 原始指针透传自调用方，仅在本调用栈内读取为只读 C 字符串。
        let locale = unsafe { c_str_to_str(raw_locale as *const c_char) }.unwrap_or("en");
        let json = persistent::build_headless_tray_snapshot_json(locale);
        match CString::new(json) {
            Ok(cstr) => cstr.into_raw(),
            Err(err) => {
                let sanitized: Vec<u8> = err.into_vec().into_iter().filter(|&b| b != 0).collect();
                CString::new(sanitized).map_or(std::ptr::null_mut(), CString::into_raw)
            }
        }
    }))
    .unwrap_or(std::ptr::null_mut())
}

/// 释放由 `flspeak_headless_get_tray_snapshot_json` 分配的 C 字符串。
#[unsafe(no_mangle)]
pub extern "C" fn flspeak_headless_free_string(ptr: *mut c_char) {
    if ptr.is_null() {
        return;
    }
    let raw_ptr = ptr as usize;
    let _ = catch_unwind(AssertUnwindSafe(move || {
        // SAFETY: 指针由本模块通过 `CString::into_raw` 分配，且仅释放一次。
        unsafe {
            drop(CString::from_raw(raw_ptr as *mut c_char));
        }
    }));
}

/// 无头模式下派发全局快捷键动作（含按住说话与语音状态切换）。
#[unsafe(no_mangle)]
pub extern "C" fn flspeak_headless_dispatch_hotkey(
    action_id_utf8: *const c_char,
    pressed: bool,
) -> bool {
    let raw_action = action_id_utf8 as usize;
    catch_unwind(AssertUnwindSafe(move || {
        // SAFETY: 原始指针透传自调用方，仅在本调用栈内读取为只读 C 字符串。
        let Some(wire_id) = (unsafe { c_str_to_str(raw_action as *const c_char) }) else {
            return false;
        };
        let Some(action) = parse_hotkey_action(wire_id) else {
            return false;
        };
        persistent::dispatch_headless_hotkey(action, pressed)
    }))
    .unwrap_or(false)
}

/// 无头模式下派发托盘菜单中的会话操作。
#[unsafe(no_mangle)]
pub extern "C" fn flspeak_headless_dispatch_tray_action(action_id_utf8: *const c_char) -> bool {
    let raw_action = action_id_utf8 as usize;
    catch_unwind(AssertUnwindSafe(move || {
        // SAFETY: 原始指针透传自调用方，仅在本调用栈内读取为只读 C 字符串。
        let Some(wire_id) = (unsafe { c_str_to_str(raw_action as *const c_char) }) else {
            return false;
        };
        let Some(action) = parse_tray_action(wire_id) else {
            return false;
        };
        persistent::dispatch_headless_tray_action(action)
    }))
    .unwrap_or(false)
}

/// 阻塞等待持久化会话与日志管道在超时预算内收尾，供无头退出阶段调用。
#[unsafe(no_mangle)]
pub extern "C" fn flspeak_headless_shutdown() -> bool {
    tracing::info!(target: "headless", "headless shutdown entry called");
    match catch_unwind(AssertUnwindSafe(
        persistent::shutdown_persistent_session_blocking,
    )) {
        Ok(completed) => completed,
        Err(_) => {
            tracing::warn!(target: "headless", "headless shutdown panicked");
            false
        }
    }
}

#[cfg(test)]
mod tests {
    use std::ffi::{CStr, CString};
    use std::sync::atomic::{AtomicUsize, Ordering};

    use super::*;
    use crate::api::session::{
        CorePowerMode, CoreSession, has_persistent_session, update_ui_settings_json,
    };

    extern "C" fn count_tray_callback(user_data: *mut c_void) {
        if user_data.is_null() {
            return;
        }
        let counter = unsafe { &*(user_data as *const AtomicUsize) };
        counter.fetch_add(1, Ordering::SeqCst);
    }

    #[tokio::test]
    async fn headless_c_abi_tray_callback_dispatch_and_shutdown() {
        let _guard = persistent::TEST_PERSISTENT_LOCK.lock().await;
        assert!(flspeak_headless_shutdown());
        assert!(!has_persistent_session());

        let dir =
            std::env::temp_dir().join(format!("flspeak-headless-c-abi-{}", std::process::id()));
        let _ = tokio::fs::remove_dir_all(&dir).await;
        tokio::fs::create_dir_all(&dir).await.unwrap();
        let store_path = dir.join("preferences.json");

        let session =
            CoreSession::attach_or_init(store_path.to_string_lossy().into_owned(), Some(false))
                .unwrap();
        let mut events = session.subscribe_for_test();
        session
            .register_server("Guild".into(), "ts.example.com:9987".into(), None)
            .await
            .unwrap();

        let callback_hits = Box::new(AtomicUsize::new(0));
        let callback_ptr = (&*callback_hits as *const AtomicUsize) as *mut c_void;
        flspeak_headless_set_tray_callback(Some(count_tray_callback), callback_ptr);
        flspeak_headless_set_active(true);

        // 等待异步 set_headless_active 任务将持久会话切入深休眠档位。
        tokio::time::timeout(std::time::Duration::from_secs(2), async {
            loop {
                let hydrated = session.hydrate().await.unwrap();
                if hydrated.power_mode == CorePowerMode::DeepSleep {
                    break;
                }
                tokio::time::sleep(std::time::Duration::from_millis(10)).await;
            }
        })
        .await
        .unwrap();

        let hits_before_locale = callback_hits.load(Ordering::SeqCst);
        // 验证 update_ui_settings_json 覆盖 locale 后立即触发无头托盘刷新并输出中文快照。
        update_ui_settings_json(r#"{"locale":"zh"}"#.into()).unwrap();
        assert!(callback_hits.load(Ordering::SeqCst) > hits_before_locale);

        let en_locale = CString::new("en-US").unwrap();
        let raw_json = flspeak_headless_get_tray_snapshot_json(en_locale.as_ptr());
        assert!(!raw_json.is_null());
        let json_str = unsafe { CStr::from_ptr(raw_json) }
            .to_str()
            .unwrap()
            .to_owned();
        flspeak_headless_free_string(raw_json);
        let parsed: serde_json::Value = serde_json::from_str(&json_str).unwrap();
        assert_eq!(parsed["tooltip"], "FlSpeak");
        assert_eq!(parsed["iconState"], "disconnected");
        // language-check: allow external-data
        assert_eq!(parsed["items"][0]["label"], "显示 FlSpeak");
        // language-check: allow external-data
        assert_eq!(parsed["items"][2]["label"], "退出");

        update_ui_settings_json(r#"{"locale":"en"}"#.into()).unwrap();
        let raw_en = flspeak_headless_get_tray_snapshot_json(en_locale.as_ptr());
        assert!(!raw_en.is_null());
        let en_json = unsafe { CStr::from_ptr(raw_en) }
            .to_str()
            .unwrap()
            .to_owned();
        flspeak_headless_free_string(raw_en);
        let parsed_en: serde_json::Value = serde_json::from_str(&en_json).unwrap();
        assert_eq!(parsed_en["items"][0]["label"], "Show FlSpeak");
        assert_eq!(parsed_en["items"][2]["label"], "Quit");

        let ptt = CString::new("pushToTalk").unwrap();
        let toggle_mic = CString::new("toggleMic").unwrap();
        let disconnect = CString::new("disconnect").unwrap();
        let unknown = CString::new("unknownAction").unwrap();
        assert!(flspeak_headless_dispatch_hotkey(ptt.as_ptr(), true));
        assert!(flspeak_headless_dispatch_hotkey(ptt.as_ptr(), false));
        assert!(flspeak_headless_dispatch_hotkey(disconnect.as_ptr(), true));
        assert!(!flspeak_headless_dispatch_hotkey(unknown.as_ptr(), true));
        assert!(!flspeak_headless_dispatch_hotkey(std::ptr::null(), true));

        assert!(flspeak_headless_dispatch_tray_action(toggle_mic.as_ptr()));
        assert!(!flspeak_headless_dispatch_tray_action(unknown.as_ptr()));
        assert!(!flspeak_headless_dispatch_tray_action(std::ptr::null()));

        drop(session);
        flspeak_headless_set_tray_callback(None, std::ptr::null_mut());
        assert!(flspeak_headless_shutdown());
        assert!(!has_persistent_session());
        tokio::time::timeout(std::time::Duration::from_secs(2), async {
            loop {
                match events.recv().await {
                    Err(tokio::sync::broadcast::error::RecvError::Closed) => break,
                    Err(tokio::sync::broadcast::error::RecvError::Lagged(_)) | Ok(_) => {}
                }
            }
        })
        .await
        .unwrap();

        // 确认未初始化会话时 C-ABI 派发安全返回 false。
        assert!(!flspeak_headless_dispatch_hotkey(ptt.as_ptr(), true));
        assert!(!flspeak_headless_dispatch_tray_action(toggle_mic.as_ptr()));
        let _ = tokio::fs::remove_dir_all(&dir).await;
    }
}
