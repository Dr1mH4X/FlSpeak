//! FFI 边界。`api/` 是 flutter_rust_bridge 唯一解析的模块，其余模块不进入桥。

pub mod api;
mod frb_generated;
pub mod headless_ffi;
pub(crate) mod persistent;

use std::panic::AssertUnwindSafe;

use flutter_rust_bridge::for_generated::{NoOpErrorListener, SimpleThreadPool};
use flutter_rust_bridge::handler::{SimpleExecutor, SimpleHandler};
use flutter_rust_bridge::{DefaultHandler, SimpleAsyncRuntime};
use tokio::runtime::Builder;

/// 收敛 FFI 层的同步线程池与 Tokio 运行时至单工作线程，避免按 CPU 核数拉起冗余线程。
pub type FfiHandler = DefaultHandler<SimpleThreadPool>;

pub(crate) fn build_ffi_handler() -> FfiHandler {
    assert_eq!(
        frb_generated::FLUTTER_RUST_BRIDGE_CODEGEN_VERSION,
        flutter_rust_bridge::for_generated::FLUTTER_RUST_BRIDGE_RUNTIME_VERSION,
        "Please ensure flutter_rust_bridge's codegen ({}) and runtime ({}) versions are the same",
        frb_generated::FLUTTER_RUST_BRIDGE_CODEGEN_VERSION,
        flutter_rust_bridge::for_generated::FLUTTER_RUST_BRIDGE_RUNTIME_VERSION,
    );
    let thread_pool = SimpleThreadPool(
        threadpool::Builder::new()
            .num_threads(1)
            .thread_name("flspeak-ffi-sync".into())
            .build(),
    );
    let runtime = match Builder::new_multi_thread()
        .worker_threads(1)
        .enable_all()
        .thread_name("flspeak-ffi")
        .build()
    {
        Ok(runtime) => runtime,
        Err(err) => panic!("failed to build FFI tokio runtime: {err}"),
    };
    SimpleHandler::new(
        SimpleExecutor::new(
            NoOpErrorListener,
            thread_pool,
            SimpleAsyncRuntime(AssertUnwindSafe(runtime)),
        ),
        NoOpErrorListener,
    )
}

#[cfg(test)]
mod tests {
    use flutter_rust_bridge::{BaseAsyncRuntime, BaseThreadPool};

    use crate::api::FLUTTER_RUST_BRIDGE_HANDLER;

    #[test]
    fn ffi_handler_converges_sync_pool_and_tokio_runtime_to_single_worker() {
        let pool = FLUTTER_RUST_BRIDGE_HANDLER.thread_pool();
        assert_eq!(pool.0.max_count(), 1);

        let (sync_tx, sync_rx) = std::sync::mpsc::channel();
        pool.execute(move || {
            let name = std::thread::current().name().unwrap_or_default().to_owned();
            let _ = sync_tx.send(name);
        });
        assert_eq!(sync_rx.recv().unwrap(), "flspeak-ffi-sync");

        let runtime = FLUTTER_RUST_BRIDGE_HANDLER.async_runtime();
        assert_eq!(runtime.0.metrics().num_workers(), 1);

        let (async_tx, async_rx) = std::sync::mpsc::channel();
        runtime.spawn(async move {
            let name = std::thread::current().name().unwrap_or_default().to_owned();
            let _ = async_tx.send(name);
        });
        assert_eq!(async_rx.recv().unwrap(), "flspeak-ffi");
    }
}

#[cfg(target_os = "android")]
mod android_context {
    use std::sync::{Arc, Mutex};

    use jni::objects::{Global, JByteArray, JObject, JValue};
    use jni::{EnvUnowned, JavaVM, jni_sig, jni_str};

    static INITIALIZED: Mutex<bool> = Mutex::new(false);

    struct JniKeyWrapProvider {
        vm: JavaVM,
        helper: Global<JObject<'static>>,
    }

    impl session::settings::KeyWrapProvider for JniKeyWrapProvider {
        fn encrypt(&self, plaintext: &[u8]) -> Result<Vec<u8>, String> {
            self.vm
                .attach_current_thread(|env| -> jni::errors::Result<Vec<u8>> {
                    let input = env.byte_array_from_slice(plaintext)?;
                    let input_obj = JObject::from(input);
                    let ret = env
                        .call_method(
                            self.helper.as_obj(),
                            jni_str!("encrypt"),
                            jni_sig!("([B)[B"),
                            &[JValue::Object(&input_obj)],
                        )?
                        .l()?;
                    let out_arr = env.cast_local::<JByteArray>(ret)?;
                    env.convert_byte_array(&out_arr)
                })
                .map_err(|err| format!("Android Keystore JNI encrypt failed: {err}"))
        }

        fn decrypt(&self, ciphertext: &[u8]) -> Result<Vec<u8>, String> {
            self.vm
                .attach_current_thread(|env| -> jni::errors::Result<Vec<u8>> {
                    let input = env.byte_array_from_slice(ciphertext)?;
                    let input_obj = JObject::from(input);
                    let ret = env
                        .call_method(
                            self.helper.as_obj(),
                            jni_str!("decrypt"),
                            jni_sig!("([B)[B"),
                            &[JValue::Object(&input_obj)],
                        )?
                        .l()?;
                    let out_arr = env.cast_local::<JByteArray>(ret)?;
                    env.convert_byte_array(&out_arr)
                })
                .map_err(|err| format!("Android Keystore JNI decrypt failed: {err}"))
        }

        fn reset_key(&self) -> Result<(), String> {
            self.vm
                .attach_current_thread(|env| -> jni::errors::Result<()> {
                    env.call_method(
                        self.helper.as_obj(),
                        jni_str!("resetKey"),
                        jni_sig!("()V"),
                        &[],
                    )?;
                    Ok(())
                })
                .map_err(|err| format!("Android Keystore JNI resetKey failed: {err}"))
        }
    }

    #[unsafe(no_mangle)]
    pub extern "system" fn Java_com_dr1mh4x_flspeak_MainActivity_nativeInitAndroidContext<
        'caller,
    >(
        mut unowned_env: EnvUnowned<'caller>,
        _this: JObject<'caller>,
        context: JObject<'caller>,
    ) {
        unowned_env
            .with_env(|env| -> jni::errors::Result<()> {
                let mut initialized = INITIALIZED
                    .lock()
                    .unwrap_or_else(|poisoned| poisoned.into_inner());
                if *initialized {
                    return Ok(());
                }
                if context.is_null() {
                    return Err(jni::errors::Error::NullPtr("context"));
                }
                let vm = env.get_java_vm()?;
                let app_context = env.new_global_ref(&context)?;
                if app_context.is_null() {
                    return Err(jni::errors::Error::NullPtr("app_context"));
                }
                // SAFETY: GlobalRef 与 JavaVM 指针在进程生命周期内持续有效，且仅初始化一次。
                unsafe {
                    ndk_context::initialize_android_context(
                        vm.get_raw().cast(),
                        app_context.into_raw().cast(),
                    );
                }
                *initialized = true;
                Ok(())
            })
            .resolve::<jni::errors::ThrowRuntimeExAndDefault>();
    }

    #[unsafe(no_mangle)]
    pub extern "system" fn Java_com_dr1mh4x_flspeak_MainActivity_nativeInitAndroidKeyStore<
        'caller,
    >(
        mut unowned_env: EnvUnowned<'caller>,
        _this: JObject<'caller>,
        helper: JObject<'caller>,
    ) {
        unowned_env
            .with_env(|env| -> jni::errors::Result<()> {
                if helper.is_null() {
                    return Err(jni::errors::Error::NullPtr("keyStore"));
                }
                let vm = env.get_java_vm()?;
                let global_helper = env.new_global_ref(&helper)?;
                session::settings::register_android_keystore_bridge(Arc::new(JniKeyWrapProvider {
                    vm,
                    helper: global_helper,
                }));
                Ok(())
            })
            .resolve::<jni::errors::ThrowRuntimeExAndDefault>();
    }
}
