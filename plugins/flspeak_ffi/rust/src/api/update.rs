//! 版本更新检查的 FFI 边界：检查是 `core/session` 的旁路，不挂在 `CoreSession` 上。

use flutter_rust_bridge::frb;
use session::UpdateState as CoreUpdateState;

use super::session::CoreError;

#[derive(Debug, Clone)]
pub struct UpdateStateView {
    pub available: bool,
    pub latest_version: Option<String>,
    pub release_url: Option<String>,
    pub release_notes: Option<String>,
}

/// 当前构建的 Cargo workspace 版本号，与更新检查基准一致。
#[frb(sync)]
pub fn app_version() -> String {
    env!("CARGO_PKG_VERSION").to_string()
}

/// 刷新更新状态，返回可直接渲染的最终结果。
pub async fn check_for_updates() -> UpdateStateView {
    UpdateStateView::from(session::check_for_updates().await)
}

/// 绕过本地 6 小时 TTL 缓存强制检查更新，失败时向上抛出 `CoreError`。
pub async fn force_check_for_updates() -> Result<UpdateStateView, CoreError> {
    session::force_check_for_updates()
        .await
        .map(UpdateStateView::from)
        .map_err(|error| CoreError::Internal {
            message: error.to_string(),
        })
}

impl From<CoreUpdateState> for UpdateStateView {
    fn from(state: CoreUpdateState) -> Self {
        Self {
            available: state.available,
            latest_version: state.latest_version,
            release_url: state.release_url,
            release_notes: state.release_notes,
        }
    }
}
