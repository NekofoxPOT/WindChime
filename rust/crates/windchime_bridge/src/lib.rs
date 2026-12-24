//! Thin bridge adaptation layer between the 6 platform-agnostic WindChime domain
//! crates and the `rust_lib_windchime` FFI entry crate.

pub use windchime_audio as audio;
pub use windchime_core as core;
pub use windchime_dsp as dsp;
pub use windchime_library as library;
pub use windchime_metadata as metadata;
pub use windchime_visual as visual;

use windchime_audio::AudioBackendKind;
use windchime_core::CIRCUIT_BREAKER_THRESHOLD;
use windchime_library::{SCHEMA_VERSION, SORT_KEY_VERSION};
use windchime_metadata::{classify_quality, AudioFormat, QualityBadge};
use windchime_visual::SAKURA_PINK_RGB;

/// Diagnostic snapshot proving all 6 domain crates are wired into the bridge layer.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct WorkspaceDiagnostics {
    pub schema_version: i32,
    pub sort_key_version: i64,
    pub eq_band_count: usize,
    pub circuit_breaker_threshold: u8,
    pub default_accent_argb: u32,
    pub default_android_backend: AudioBackendKind,
    pub dsd_sample_badge: QualityBadge,
}

/// Returns compile-time / constant workspace diagnostics without touching OS resources.
pub fn workspace_diagnostics() -> WorkspaceDiagnostics {
    WorkspaceDiagnostics {
        schema_version: SCHEMA_VERSION,
        sort_key_version: SORT_KEY_VERSION,
        eq_band_count: windchime_dsp::default_flat_eq().len(),
        circuit_breaker_threshold: CIRCUIT_BREAKER_THRESHOLD,
        default_accent_argb: SAKURA_PINK_RGB.to_argb_u32(0xFF),
        default_android_backend: AudioBackendKind::AAudio,
        dsd_sample_badge: classify_quality(AudioFormat::Dsf, 2_822_400, 1),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn diagnostics_reflect_locked_defaults() {
        let diag = workspace_diagnostics();
        assert_eq!(diag.schema_version, library::SCHEMA_VERSION);
        assert_eq!(diag.sort_key_version, 1);
        assert_eq!(diag.eq_band_count, 10);
        assert_eq!(diag.circuit_breaker_threshold, 3);
        assert_eq!(diag.default_accent_argb, 0xFFF4_C6CE);
        assert_eq!(diag.default_android_backend, AudioBackendKind::AAudio);
        assert_eq!(diag.dsd_sample_badge, QualityBadge::Dsd);
    }
}
