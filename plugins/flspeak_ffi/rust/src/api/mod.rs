pub mod session;
pub mod update;

use std::sync::LazyLock;

/// 自定义 FFI 调度器：收敛为单同步线程与单 worker Tokio 运行时，由代码生成器自动复用。
pub static FLUTTER_RUST_BRIDGE_HANDLER: LazyLock<crate::FfiHandler> =
    LazyLock::new(crate::build_ffi_handler);
