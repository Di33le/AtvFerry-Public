use std::path::PathBuf;
use std::sync::{Mutex, OnceLock};

use crate::error::{CoreError, Result};

pub const DEFAULT_ANISETTE_URL: &str = "https://mac-ani.jkcoxson.com";
pub const FALLBACK_ANISETTE_URL: &str = "https://ani.sidestore.io";
pub const HOST_NAME: &str = "AtvFerry";

static DATA_DIR: OnceLock<Mutex<Option<PathBuf>>> = OnceLock::new();

fn slot() -> &'static Mutex<Option<PathBuf>> {
    DATA_DIR.get_or_init(|| Mutex::new(None))
}

pub fn init_data_dir(path: PathBuf) -> Result<()> {
    std::fs::create_dir_all(&path)?;
    std::fs::create_dir_all(path.join("pairing_files"))?;
    std::fs::create_dir_all(path.join("tmp"))?;
    *slot().lock().expect("data dir mutex") = Some(path);
    Ok(())
}

pub fn data_dir() -> Result<PathBuf> {
    slot()
        .lock()
        .expect("data dir mutex")
        .clone()
        .ok_or(CoreError::NotInitialized)
}

pub fn accounts_path() -> Result<PathBuf> {
    Ok(data_dir()?.join("accounts.json"))
}

pub fn pairing_dir() -> Result<PathBuf> {
    Ok(data_dir()?.join("pairing_files"))
}

pub fn pairing_plist(udid: &str) -> Result<PathBuf> {
    Ok(pairing_dir()?.join(format!("{udid}.plist")))
}

pub fn pairing_json(udid: &str) -> Result<PathBuf> {
    Ok(pairing_dir()?.join(format!("{udid}.json")))
}

pub fn anisette_config(email: &str, server: &str, login: bool) -> Result<plume_core::AnisetteConfiguration> {
    let url = if server.trim().is_empty() {
        DEFAULT_ANISETTE_URL
    } else {
        server.trim()
    };
    Ok(plume_core::AnisetteConfiguration::default()
        .set_configuration_path(data_dir()?)
        .set_account_id(email.to_string())
        .set_anisette_url_v3(url.to_string())
        .set_legacy_server_url_v3(FALLBACK_ANISETTE_URL.to_string())
        .set_login_mode(login))
}

pub fn sanitize_udid(udid: &str) -> Result<String> {
    let trimmed = udid.trim();
    if trimmed.is_empty()
        || !trimmed
            .chars()
            .all(|c| c.is_ascii_alphanumeric() || c == '-' || c == '_')
    {
        return Err(CoreError::InvalidArg("udid".into()));
    }
    Ok(trimmed.to_string())
}

