//! Application lifecycle & diagnostics FFI commands.

use windchime_bridge::audio::AudioBackendKind;
use windchime_bridge::metadata::QualityBadge;

use crate::api::dto::{
    ApiError, AudioBackendKindDto, AudioDiagnosticsDto, EngineInitReportDto, QualityBadgeDto,
    WorkspaceDiagnosticsDto,
};
use crate::runtime::runtime;

/// Initializes the Rust WindChime engine (opens SQLite WAL database & applies migrations).
pub fn init_engine(
    db_path: String,
    cover_cache_dir: String,
) -> Result<EngineInitReportDto, ApiError> {
    runtime().init_engine(db_path, cover_cache_dir)
}

/// Returns compile-time workspace invariants (sync diagnostic helper).
#[flutter_rust_bridge::frb(sync)]
pub fn get_workspace_diagnostics() -> WorkspaceDiagnosticsDto {
    let diag = windchime_bridge::workspace_diagnostics();
    WorkspaceDiagnosticsDto {
        schema_version: diag.schema_version,
        sort_key_version: diag.sort_key_version,
        eq_band_count: diag.eq_band_count as u32,
        circuit_breaker_threshold: diag.circuit_breaker_threshold,
        default_accent_argb: diag.default_accent_argb,
        default_android_backend: match diag.default_android_backend {
            AudioBackendKind::AAudio => AudioBackendKindDto::AAudio,
            AudioBackendKind::OpenSlEs => AudioBackendKindDto::OpenSlEs,
            AudioBackendKind::AudioTrack => AudioBackendKindDto::AudioTrack,
            AudioBackendKind::CpalDesktop => AudioBackendKindDto::CpalDesktop,
            AudioBackendKind::OhAudio => AudioBackendKindDto::OhAudio,
            AudioBackendKind::Null => AudioBackendKindDto::Null,
        },
        dsd_sample_badge: match diag.dsd_sample_badge {
            QualityBadge::Standard => QualityBadgeDto::Standard,
            QualityBadge::HiRes => QualityBadgeDto::HiRes,
            QualityBadge::Dsd => QualityBadgeDto::Dsd,
        },
    }
}

/// Returns live audio backend & hardware sample-rate diagnostics (D8).
pub fn get_audio_diagnostics() -> Result<AudioDiagnosticsDto, ApiError> {
    runtime().audio_diagnostics()
}

/// Wipes all cached covers, database tables, playback queue/state, and user preferences
/// back to a clean fresh-install state.
pub fn reset_app_data() -> Result<(), ApiError> {
    runtime().reset_app_data()
}
