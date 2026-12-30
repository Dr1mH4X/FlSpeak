//! 系统音频设备变更监听：零轮询、系统回调内零分配/零锁/零日志。

use crate::AudioError;

/// 发生变更的音频设备方向。
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum DeviceFlow {
    Input,
    Output,
    All,
}

/// 系统音频设备监听器句柄；Drop 时自动注销系统监听并回收资源。
pub struct DeviceWatcher {
    _inner: platform::PlatformWatcher,
}

impl DeviceWatcher {
    /// 启动系统音频设备监听；回调可能来自操作系统内部通知线程，必须无阻塞且线程安全。
    pub fn start(
        on_change: impl Fn(DeviceFlow) + Send + Sync + 'static,
    ) -> Result<Self, AudioError> {
        let inner = platform::PlatformWatcher::start(Box::new(on_change))?;
        Ok(Self { _inner: inner })
    }
}

#[cfg(target_os = "windows")]
mod platform {
    use std::marker::PhantomData;
    use std::sync::mpsc;
    use std::thread::{self, JoinHandle};

    use windows::Win32::Media::Audio::{
        DEVICE_STATE, DEVICE_STATE_ACTIVE, DEVICE_STATE_DISABLED, DEVICE_STATE_NOTPRESENT,
        DEVICE_STATE_UNPLUGGED, EDataFlow, ERole, IMMDeviceEnumerator, IMMNotificationClient,
        MMDeviceEnumerator, eAll, eCapture, eCommunications, eConsole, eRender,
    };
    use windows::Win32::System::Com::{
        CLSCTX_ALL, COINIT_MULTITHREADED, CoCreateInstance, CoInitializeEx, CoUninitialize,
    };

    use super::DeviceFlow;
    use crate::AudioError;

    struct ComGuard {
        _not_send_sync: PhantomData<*mut ()>,
    }

    impl ComGuard {
        fn init_mta() -> Result<Self, AudioError> {
            // SAFETY: Initializes a multi-threaded COM apartment on the dedicated watcher thread.
            // Any failure (including `RPC_E_CHANGED_MODE`) aborts startup so COM objects are never
            // created inside an unexpected or foreign apartment.
            let hr = unsafe { CoInitializeEx(None, COINIT_MULTITHREADED) };
            if hr.is_err() {
                crate::log_warn!(
                    hresult = format!("{hr:?}");
                    "failed to initialize COM for audio device watcher"
                );
                return Err(AudioError::Engine(format!(
                    "failed to initialize COM MTA for audio device watcher: {hr:?}"
                )));
            }
            Ok(Self {
                _not_send_sync: PhantomData,
            })
        }
    }

    impl Drop for ComGuard {
        fn drop(&mut self) {
            // SAFETY: Pairs 1:1 with the successful `CoInitializeEx` on this exact worker thread;
            // all COM interfaces on this thread are explicitly dropped before `ComGuard`.
            unsafe {
                CoUninitialize();
            }
        }
    }

    #[inline]
    pub(super) fn map_data_flow(flow: EDataFlow) -> Option<DeviceFlow> {
        if flow == eRender {
            Some(DeviceFlow::Output)
        } else if flow == eCapture {
            Some(DeviceFlow::Input)
        } else if flow == eAll {
            Some(DeviceFlow::All)
        } else {
            None
        }
    }

    #[inline]
    pub(super) fn is_handled_role(role: ERole) -> bool {
        role == eConsole || role == eCommunications
    }

    #[inline]
    pub(super) fn is_relevant_state(state: DEVICE_STATE) -> bool {
        matches!(
            state,
            DEVICE_STATE_ACTIVE
                | DEVICE_STATE_DISABLED
                | DEVICE_STATE_NOTPRESENT
                | DEVICE_STATE_UNPLUGGED
        )
    }

    // `windows-implement 0.60` generates `IUnknownImpl` methods (`Release`/`GetTrustLevel`) that
    // omit inner `unsafe {}` blocks required by Rust Edition 2024.
    #[expect(unsafe_op_in_unsafe_fn)]
    mod com_client {
        use windows::Win32::Foundation::PROPERTYKEY;
        use windows::Win32::Media::Audio::{
            DEVICE_STATE, EDataFlow, ERole, IMMNotificationClient, IMMNotificationClient_Impl,
        };
        use windows_core::PCWSTR;

        use super::{is_handled_role, is_relevant_state, map_data_flow};
        use crate::watcher::DeviceFlow;

        #[windows_core::implement(IMMNotificationClient)]
        pub(super) struct NotificationClient {
            pub(super) on_change: Box<dyn Fn(DeviceFlow) + Send + Sync>,
        }

        impl IMMNotificationClient_Impl for NotificationClient_Impl {
            fn OnDeviceStateChanged(
                &self,
                _pwstrdeviceid: &PCWSTR,
                dwnewstate: DEVICE_STATE,
            ) -> windows_core::Result<()> {
                if is_relevant_state(dwnewstate) {
                    (self.on_change)(DeviceFlow::All);
                }
                Ok(())
            }

            fn OnDeviceAdded(&self, _pwstrdeviceid: &PCWSTR) -> windows_core::Result<()> {
                (self.on_change)(DeviceFlow::All);
                Ok(())
            }

            fn OnDeviceRemoved(&self, _pwstrdeviceid: &PCWSTR) -> windows_core::Result<()> {
                (self.on_change)(DeviceFlow::All);
                Ok(())
            }

            fn OnDefaultDeviceChanged(
                &self,
                flow: EDataFlow,
                role: ERole,
                _pwstrdefaultdeviceid: &PCWSTR,
            ) -> windows_core::Result<()> {
                if is_handled_role(role)
                    && let Some(mapped_flow) = map_data_flow(flow)
                {
                    (self.on_change)(mapped_flow);
                }
                Ok(())
            }

            fn OnPropertyValueChanged(
                &self,
                _pwstrdeviceid: &PCWSTR,
                _key: &PROPERTYKEY,
            ) -> windows_core::Result<()> {
                Ok(())
            }
        }
    }

    fn run_watcher_thread(
        on_change: Box<dyn Fn(DeviceFlow) + Send + Sync>,
        ready_tx: mpsc::Sender<Result<(), AudioError>>,
        shutdown_rx: mpsc::Receiver<()>,
    ) {
        let _com = match ComGuard::init_mta() {
            Ok(guard) => guard,
            Err(err) => {
                let _ = ready_tx.send(Err(err));
                return;
            }
        };

        // SAFETY: COM MTA is initialized on this dedicated thread; `MMDeviceEnumerator`
        // instantiates the system `IMMDeviceEnumerator` interface.
        let enumerator: IMMDeviceEnumerator =
            match unsafe { CoCreateInstance(&MMDeviceEnumerator, None, CLSCTX_ALL) } {
                Ok(enumerator) => enumerator,
                Err(err) => {
                    crate::log_warn!(
                        error = err.to_string();
                        "failed to create audio device enumerator"
                    );
                    let _ = ready_tx.send(Err(AudioError::Device(format!(
                        "failed to create MMDeviceEnumerator for device watcher: {err}"
                    ))));
                    return;
                }
            };

        let client: IMMNotificationClient = com_client::NotificationClient { on_change }.into();

        // SAFETY: `enumerator` and `client` are valid COM interfaces created in this MTA thread;
        // this thread unregisters `client` and drops both interfaces before `ComGuard` drops.
        if let Err(err) = unsafe { enumerator.RegisterEndpointNotificationCallback(&client) } {
            crate::log_warn!(
                error = err.to_string();
                "failed to register audio device notification callback"
            );
            drop(client);
            drop(enumerator);
            let _ = ready_tx.send(Err(AudioError::Device(format!(
                "failed to register MMDevice notification callback: {err}"
            ))));
            return;
        }

        crate::log_info!("windows audio device watcher started");
        let _ = ready_tx.send(Ok(()));
        let _ = shutdown_rx.recv();

        // SAFETY: Synchronously unregisters `client` from `enumerator` on the owning MTA thread,
        // waiting for any in-flight OS callback to return before releasing either COM interface.
        if let Err(err) = unsafe { enumerator.UnregisterEndpointNotificationCallback(&client) } {
            crate::log_warn!(
                error = err.to_string();
                "failed to unregister audio device notification callback"
            );
        }
        drop(client);
        drop(enumerator);
        crate::log_info!("windows audio device watcher stopped");
    }

    pub(super) struct PlatformWatcher {
        shutdown_tx: Option<mpsc::Sender<()>>,
        thread: Option<JoinHandle<()>>,
    }

    impl PlatformWatcher {
        pub(super) fn start(
            on_change: Box<dyn Fn(DeviceFlow) + Send + Sync>,
        ) -> Result<Self, AudioError> {
            let (shutdown_tx, shutdown_rx) = mpsc::channel::<()>();
            let (ready_tx, ready_rx) = mpsc::channel::<Result<(), AudioError>>();

            let thread = thread::Builder::new()
                .name("wasapi-device-watcher".into())
                .spawn(move || run_watcher_thread(on_change, ready_tx, shutdown_rx))
                .map_err(|err| {
                    crate::log_warn!(
                        error = err.to_string();
                        "failed to spawn windows audio device watcher thread"
                    );
                    AudioError::Engine(format!(
                        "failed to spawn WASAPI device watcher thread: {err}"
                    ))
                })?;

            match ready_rx.recv() {
                Ok(Ok(())) => Ok(Self {
                    shutdown_tx: Some(shutdown_tx),
                    thread: Some(thread),
                }),
                Ok(Err(err)) => {
                    drop(shutdown_tx);
                    let _ = thread.join();
                    Err(err)
                }
                Err(_) => {
                    drop(shutdown_tx);
                    let _ = thread.join();
                    Err(AudioError::Engine(
                        "WASAPI device watcher thread terminated before startup completed".into(),
                    ))
                }
            }
        }
    }

    impl Drop for PlatformWatcher {
        fn drop(&mut self) {
            drop(self.shutdown_tx.take());
            if let Some(handle) = self.thread.take()
                && handle.thread().id() != thread::current().id()
            {
                let _ = handle.join();
            }
        }
    }
}

#[cfg(target_os = "macos")]
mod platform {
    use std::ffi::c_void;
    use std::ptr::NonNull;
    use std::sync::mpsc;
    use std::thread::{self, JoinHandle};

    use objc2_core_audio::{
        AudioObjectAddPropertyListener, AudioObjectID, AudioObjectPropertyAddress,
        AudioObjectPropertySelector, AudioObjectRemovePropertyListener, kAudioHardwareNoError,
        kAudioHardwarePropertyDefaultInputDevice, kAudioHardwarePropertyDefaultOutputDevice,
        kAudioHardwarePropertyDevices, kAudioObjectPropertyElementMain,
        kAudioObjectPropertyScopeGlobal, kAudioObjectSystemObject,
    };

    use super::DeviceFlow;
    use crate::AudioError;

    type OSStatus = i32;

    const WATCHED_PROPERTIES: [AudioObjectPropertyAddress; 3] = [
        AudioObjectPropertyAddress {
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain,
        },
        AudioObjectPropertyAddress {
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain,
        },
        AudioObjectPropertyAddress {
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain,
        },
    ];

    pub(super) struct ListenerContext {
        pub(super) on_change: Box<dyn Fn(DeviceFlow) + Send + Sync>,
    }

    #[inline]
    pub(super) fn map_property_selector(
        selector: AudioObjectPropertySelector,
    ) -> Option<DeviceFlow> {
        if selector == kAudioHardwarePropertyDevices {
            Some(DeviceFlow::All)
        } else if selector == kAudioHardwarePropertyDefaultInputDevice {
            Some(DeviceFlow::Input)
        } else if selector == kAudioHardwarePropertyDefaultOutputDevice {
            Some(DeviceFlow::Output)
        } else {
            None
        }
    }

    pub(super) unsafe extern "C-unwind" fn property_listener_proc(
        _object_id: AudioObjectID,
        num_addresses: u32,
        addresses: NonNull<AudioObjectPropertyAddress>,
        client_data: *mut c_void,
    ) -> OSStatus {
        if client_data.is_null() || num_addresses == 0 {
            return kAudioHardwareNoError;
        }
        // SAFETY: `client_data` points to an immutable `ListenerContext` that remains live until
        // after every registered listener has been removed via `AudioObjectRemovePropertyListener`.
        let context = unsafe { &*(client_data as *const ListenerContext) };
        // SAFETY: CoreAudio passes a valid pointer to `num_addresses` property addresses.
        let properties =
            unsafe { std::slice::from_raw_parts(addresses.as_ptr(), num_addresses as usize) };
        for address in properties {
            if let Some(flow) = map_property_selector(address.mSelector) {
                (context.on_change)(flow);
            }
        }
        kAudioHardwareNoError
    }

    struct RegisteredListeners {
        object_id: AudioObjectID,
        registered: usize,
        context: *mut ListenerContext,
    }

    impl RegisteredListeners {
        fn register_all(
            object_id: AudioObjectID,
            on_change: Box<dyn Fn(DeviceFlow) + Send + Sync>,
        ) -> Result<Self, AudioError> {
            let context = Box::into_raw(Box::new(ListenerContext { on_change }));
            let mut guard = Self {
                object_id,
                registered: 0,
                context,
            };
            for address in &WATCHED_PROPERTIES {
                // SAFETY: `address` is `'static`, `property_listener_proc` matches CoreAudio's
                // `AudioObjectPropertyListenerProc` ABI, and `guard.context` stays live until
                // `Drop` unregisters all successfully added listeners on this same thread.
                let status = unsafe {
                    AudioObjectAddPropertyListener(
                        object_id,
                        NonNull::from(address),
                        Some(property_listener_proc),
                        guard.context.cast(),
                    )
                };
                if status != kAudioHardwareNoError {
                    crate::log_warn!(
                        status = status;
                        "failed to register coreaudio device property listener"
                    );
                    return Err(AudioError::Device(format!(
                        "failed to register CoreAudio device property listener: OSStatus {status}"
                    )));
                }
                guard.registered += 1;
            }
            Ok(guard)
        }
    }

    impl Drop for RegisteredListeners {
        fn drop(&mut self) {
            for address in WATCHED_PROPERTIES[..self.registered].iter().rev() {
                // SAFETY: Unregisters each previously added listener on the exact thread that
                // registered it before freeing `self.context`.
                let status = unsafe {
                    AudioObjectRemovePropertyListener(
                        self.object_id,
                        NonNull::from(address),
                        Some(property_listener_proc),
                        self.context.cast(),
                    )
                };
                if status != kAudioHardwareNoError {
                    crate::log_warn!(
                        status = status;
                        "failed to remove coreaudio device property listener"
                    );
                }
            }
            // SAFETY: All registered listeners have been removed; reclaim the `Box` allocated in
            // `register_all`.
            unsafe {
                drop(Box::from_raw(self.context));
            }
        }
    }

    pub(super) struct PlatformWatcher {
        shutdown_tx: Option<mpsc::Sender<()>>,
        thread: Option<JoinHandle<()>>,
    }

    impl PlatformWatcher {
        pub(super) fn start(
            on_change: Box<dyn Fn(DeviceFlow) + Send + Sync>,
        ) -> Result<Self, AudioError> {
            let (shutdown_tx, shutdown_rx) = mpsc::channel::<()>();
            let (ready_tx, ready_rx) = mpsc::channel::<Result<(), AudioError>>();

            let thread = thread::Builder::new()
                .name("coreaudio-device-watcher".into())
                .spawn(move || {
                    let object_id = kAudioObjectSystemObject as AudioObjectID;
                    match RegisteredListeners::register_all(object_id, on_change) {
                        Ok(listeners) => {
                            crate::log_info!("macos audio device watcher started");
                            let _ = ready_tx.send(Ok(()));
                            let _ = shutdown_rx.recv();
                            drop(listeners);
                            crate::log_info!("macos audio device watcher stopped");
                        }
                        Err(err) => {
                            let _ = ready_tx.send(Err(err));
                        }
                    }
                })
                .map_err(|err| {
                    crate::log_warn!(
                        error = err.to_string();
                        "failed to spawn macos audio device watcher thread"
                    );
                    AudioError::Device(format!(
                        "failed to spawn CoreAudio device watcher thread: {err}"
                    ))
                })?;

            match ready_rx.recv() {
                Ok(Ok(())) => Ok(Self {
                    shutdown_tx: Some(shutdown_tx),
                    thread: Some(thread),
                }),
                Ok(Err(err)) => {
                    drop(shutdown_tx);
                    let _ = thread.join();
                    Err(err)
                }
                Err(_) => {
                    drop(shutdown_tx);
                    let _ = thread.join();
                    Err(AudioError::Device(
                        "CoreAudio device watcher thread terminated before startup completed"
                            .into(),
                    ))
                }
            }
        }
    }

    impl Drop for PlatformWatcher {
        fn drop(&mut self) {
            drop(self.shutdown_tx.take());
            if let Some(handle) = self.thread.take()
                && handle.thread().id() != thread::current().id()
            {
                let _ = handle.join();
            }
        }
    }
}

#[cfg(not(any(target_os = "windows", target_os = "macos")))]
mod platform {
    use super::DeviceFlow;
    use crate::AudioError;

    pub(super) struct PlatformWatcher {}

    impl PlatformWatcher {
        pub(super) fn start(
            _on_change: Box<dyn Fn(DeviceFlow) + Send + Sync>,
        ) -> Result<Self, AudioError> {
            Ok(Self {})
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn assert_send<T: Send>() {}

    #[test]
    fn device_watcher_is_send() {
        assert_send::<DeviceWatcher>();
    }

    #[cfg(target_os = "macos")]
    #[test]
    fn macos_selector_mapping_and_callback_dispatch() {
        use std::ptr::NonNull;
        use std::sync::{Arc, Mutex};

        use objc2_core_audio::{
            AudioObjectPropertyAddress, kAudioHardwareNoError,
            kAudioHardwarePropertyDefaultInputDevice, kAudioHardwarePropertyDefaultOutputDevice,
            kAudioHardwarePropertyDevices, kAudioObjectPropertyElementMain,
            kAudioObjectPropertyScopeGlobal,
        };

        assert_eq!(
            platform::map_property_selector(kAudioHardwarePropertyDevices),
            Some(DeviceFlow::All)
        );
        assert_eq!(
            platform::map_property_selector(kAudioHardwarePropertyDefaultInputDevice),
            Some(DeviceFlow::Input)
        );
        assert_eq!(
            platform::map_property_selector(kAudioHardwarePropertyDefaultOutputDevice),
            Some(DeviceFlow::Output)
        );
        assert_eq!(platform::map_property_selector(0), None);

        let received = Arc::new(Mutex::new(Vec::new()));
        let sink = Arc::clone(&received);
        let ctx = platform::ListenerContext {
            on_change: Box::new(move |flow| {
                sink.lock().unwrap().push(flow);
            }),
        };

        let addresses = [
            AudioObjectPropertyAddress {
                mSelector: kAudioHardwarePropertyDevices,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain,
            },
            AudioObjectPropertyAddress {
                mSelector: 0,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain,
            },
            AudioObjectPropertyAddress {
                mSelector: kAudioHardwarePropertyDefaultInputDevice,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain,
            },
            AudioObjectPropertyAddress {
                mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain,
            },
        ];

        // Null context or zero addresses must be ignored safely.
        let status_null = unsafe {
            platform::property_listener_proc(
                1,
                addresses.len() as u32,
                NonNull::from(&addresses[0]),
                std::ptr::null_mut(),
            )
        };
        assert_eq!(status_null, kAudioHardwareNoError);
        assert!(received.lock().unwrap().is_empty());

        let status_zero = unsafe {
            platform::property_listener_proc(
                1,
                0,
                NonNull::from(&addresses[0]),
                (&ctx as *const platform::ListenerContext).cast_mut().cast(),
            )
        };
        assert_eq!(status_zero, kAudioHardwareNoError);
        assert!(received.lock().unwrap().is_empty());

        let status = unsafe {
            platform::property_listener_proc(
                1,
                addresses.len() as u32,
                NonNull::from(&addresses[0]),
                (&ctx as *const platform::ListenerContext).cast_mut().cast(),
            )
        };
        assert_eq!(status, kAudioHardwareNoError);
        assert_eq!(
            *received.lock().unwrap(),
            vec![DeviceFlow::All, DeviceFlow::Input, DeviceFlow::Output]
        );
    }

    #[cfg(target_os = "macos")]
    #[test]
    fn macos_device_watcher_starts_and_stops_cleanly() {
        let watcher = DeviceWatcher::start(|_| {}).expect("CoreAudio device watcher should start");
        drop(watcher);
    }

    #[cfg(target_os = "windows")]
    #[test]
    fn windows_mapping_helpers_match_contract() {
        use windows::Win32::Media::Audio::{
            DEVICE_STATE, DEVICE_STATE_ACTIVE, DEVICE_STATE_DISABLED, DEVICE_STATE_NOTPRESENT,
            DEVICE_STATE_UNPLUGGED, EDataFlow, ERole, eAll, eCapture, eCommunications, eConsole,
            eRender,
        };

        assert_eq!(platform::map_data_flow(eRender), Some(DeviceFlow::Output));
        assert_eq!(platform::map_data_flow(eCapture), Some(DeviceFlow::Input));
        assert_eq!(platform::map_data_flow(eAll), Some(DeviceFlow::All));
        assert_eq!(platform::map_data_flow(EDataFlow(99)), None);

        assert!(platform::is_handled_role(eConsole));
        assert!(platform::is_handled_role(eCommunications));
        assert!(!platform::is_handled_role(ERole(1)));

        assert!(platform::is_relevant_state(DEVICE_STATE_ACTIVE));
        assert!(platform::is_relevant_state(DEVICE_STATE_DISABLED));
        assert!(platform::is_relevant_state(DEVICE_STATE_NOTPRESENT));
        assert!(platform::is_relevant_state(DEVICE_STATE_UNPLUGGED));
        assert!(!platform::is_relevant_state(DEVICE_STATE(0)));
        assert!(!platform::is_relevant_state(DEVICE_STATE(16)));
    }
}
