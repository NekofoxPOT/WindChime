//! Strongly-typed application settings & audio backend fallback commands (D3 / D11).

use windchime_bridge::library;

use crate::api::dto::{
    ApiError, AudioAdvancedOptionsDto, AudioBackendPreferenceDto, LibraryScopeDto,
    NwceBackupReportDto, SettingEntryDto,
};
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
    } else if trimmed_key == crate::runtime::SETTING_KEY_QUEUE_SHUFFLE_LOCK {
        let enabled = value.trim() == "true" || value.trim() == "1";
        runtime().set_shuffle_lock_memory_only(enabled);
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
    runtime().set_backend_preference(backend)?;
    let encoded = match backend {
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

/// Returns current persisted advanced audio DSP options (gapless / fade / buffer / SRC).
pub fn get_audio_dsp_options() -> Result<AudioAdvancedOptionsDto, ApiError> {
    runtime().get_audio_dsp_options()
}

/// Persists and hot-applies advanced audio DSP options (gapless / fade / buffer / SRC).
pub fn set_audio_dsp_options(options: AudioAdvancedOptionsDto) -> Result<(), ApiError> {
    runtime().set_audio_dsp_options(options)
}

/// Exports user settings, fingerprint-bound favorites, internal playlists, and optional avatar to `.nwce` (D19).
pub fn export_nwce_backup(
    dest_path: String,
    avatar_path: Option<String>,
) -> Result<NwceBackupReportDto, ApiError> {
    let trimmed_dest = dest_path.trim();
    if trimmed_dest.is_empty() {
        return Err(ApiError::invalid_argument("备份目标路径不能为空"));
    }
    let avatar_buf = avatar_path
        .as_deref()
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .map(std::path::PathBuf::from);
    let report = runtime().with_db(|conn| {
        library::export_nwce_backup(
            conn,
            std::path::Path::new(trimmed_dest),
            avatar_buf.as_deref(),
        )
        .map_err(|e| ApiError::storage(e.to_string()))
    })?;
    Ok(NwceBackupReportDto {
        settings_count: report.settings_count,
        favorites_count: report.favorites_count,
        playlists_count: report.playlists_count,
        matched_playlist_tracks: report.matched_playlist_tracks,
        has_avatar: report.has_avatar,
        restored_avatar_path: report.restored_avatar_path,
    })
}

/// Verifies integrity checksum and restores settings, favorites, internal playlists, and avatar from `.nwce` (D19).
pub fn import_nwce_backup(
    src_path: String,
    avatar_dest_dir: Option<String>,
) -> Result<NwceBackupReportDto, ApiError> {
    let trimmed_src = src_path.trim();
    if trimmed_src.is_empty() {
        return Err(ApiError::invalid_argument("备份文件路径不能为空"));
    }
    let avatar_dir_buf = avatar_dest_dir
        .as_deref()
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .map(std::path::PathBuf::from);
    let report = runtime().with_db_mut(|conn| {
        library::import_nwce_backup(
            conn,
            std::path::Path::new(trimmed_src),
            avatar_dir_buf.as_deref(),
            now_unix_ms(),
        )
        .map_err(|e| match e {
            library::LibraryError::InvalidBackup(msg) => ApiError::invalid_argument(msg),
            other => ApiError::storage(other.to_string()),
        })
    })?;
    runtime().sync_runtime_prefs_from_db();
    runtime().emit_library_updated(vec![
        LibraryScopeDto::Settings,
        LibraryScopeDto::Favorites,
        LibraryScopeDto::Playlists,
    ]);
    Ok(NwceBackupReportDto {
        settings_count: report.settings_count,
        favorites_count: report.favorites_count,
        playlists_count: report.playlists_count,
        matched_playlist_tracks: report.matched_playlist_tracks,
        has_avatar: report.has_avatar,
        restored_avatar_path: report.restored_avatar_path,
    })
}
