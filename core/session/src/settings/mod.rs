pub mod manager;
pub mod schema;

pub use manager::SettingsManager;
pub use schema::{AppSettings, AudioSettings, HotkeyBinding, NetworkSettings, UiSettings};
