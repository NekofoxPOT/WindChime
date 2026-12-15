//! Strongly-typed application settings & audio backend fallback commands (D3 / D11).

use windchime_bridge::library;

use crate::api::dto::{ApiError, AudioBackendPreferenceDto, LibraryScopeDto, SettingEntryDto};
use crate::runtime::{now_unix_ms, runtime};

const SETTING_KEY_AUDIO_BACKEND: &str = "audio.backend_preference";

pub fn get_setting(key: String) -> Result<Option<String>, ApiError> {
    if key.trim().is_empty() {
        return Err(ApiError::invalid_argument("setting key must not be empty"));
    }
    runtime().with_db(|conn| {
        library::get_kv(conn, key.trim()).map_err(|e| ApiError::storage(e.to_string()))
    })
}

pub fn set_setting(key: String, value: String) -> Result<(), ApiError> {
    let trimmed_key = key.trim();
    if trimmed_key.is_empty() {
        return Err(ApiError::invalid_argument("setting key must not be empty"));
    }
    runtime().with_db(|conn| {
        library::set_kv(conn, trimmed_key, &value, now_unix_ms())
            .map_err(|e| ApiError::storage(e.to_string()))
    })?;
    if trimmed_key == crate::runtime::SETTING_KEY_SLEEP_STOP_AFTER_CURRENT {
        let enabled = value.trim() == "true" || value.trim() == "1";
        runtime().set_sleep_stop_after_current_pref(enabled)?;
    }
    runtime().emit_library_updated(vec![LibraryScopeDto::Settings]);
    Ok(())
}

pub fn get_all_settings() -> Result<Vec<SettingEntryDto>, ApiError> {
    runtime().with_db(|conn| {
        let rows = library::list_kv(conn).map_err(|e| ApiError::storage(e.to_string()))?;
        Ok(rows
            .into_iter()
            .map(|(key, value)| SettingEntryDto { key, value })
            .collect())
    })
}

/// Persists advanced audio output backend fallback preference without exposing dual-kernel UX (D3/D11).
pub fn set_audio_backend_preference(backend: AudioBackendPreferenceDto) -> Result<(), ApiError> {
    let effective = crate::runtime::resolve_backend_preference(backend);
    runtime().set_backend_preference(effective)?;
    let encoded = match effective {
        AudioBackendPreferenceDto::Auto => "auto",
        AudioBackendPreferenceDto::AAudio => "aaudio",
        AudioBackendPreferenceDto::OpenSlEs => "opensles",
        AudioBackendPreferenceDto::AudioTrack => "audiotrack",
    };
    // Persist when DB is initialized; allow pre-init calls to still update runtime memory.
    let _ = runtime().with_db(|conn| {
        library::set_kv(conn, SETTING_KEY_AUDIO_BACKEND, encoded, now_unix_ms())
            .map_err(|e| ApiError::storage(e.to_string()))
    });
    Ok(())
}
