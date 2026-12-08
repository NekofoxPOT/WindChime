//! Application domain orchestration for WindChime (铃音):
//! playback modes, consecutive failure circuit breaker, structured toast codes,
//! sleep timer state, v0.8 two-phase migrator, and domain error taxonomy.

pub mod migrate;
pub mod queue;

pub use migrate::{
    dry_run_v08_migration, execute_v08_migration, LegacyMigrationReport, KV_MIGRATION_DONE,
    KV_MIGRATION_HASH,
};
pub use queue::{NavigationOutcome, QueueNavigator};
pub use windchime_audio::{AudioBackendKind, AudioSink, AudioSinkError, GenerationCounter};
pub use windchime_dsp::{AudioSpec, EqBand, EQ_BAND_FREQUENCIES_HZ};
pub use windchime_library::{LibraryError, LibraryRoot, LibraryRootKind};
pub use windchime_metadata::{AudioFormat, ContentFingerprint, QualityBadge, TrackMetadata};
pub use windchime_visual::{CoverPalette, CoverTier, RgbColor, SAKURA_PINK_RGB};

/// Consecutive playback failures required to trip the circuit breaker (doc/04).
pub const CIRCUIT_BREAKER_THRESHOLD: u8 = 3;

/// Four playback order modes preserved from the WindChime specification.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum PlayMode {
    Sequential,
    ListLoop,
    SingleLoop,
    Shuffle,
}

/// High-level playback lifecycle state.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum PlaybackStatus {
    Stopped,
    Buffering,
    Playing,
    Paused,
    Ended,
}

/// Structured toast event codes mapped to WindChime kaomoji copy on the Flutter side.
/// Raw localized strings never cross the FFI boundary.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum ToastCode {
    CircuitBreakerTripped,
    TrackLoadFailedSkipping,
    WrappedToStart,
    WrappedToEnd,
    ListPlaybackFinished,
    SleepTimerPaused,
    SleepTimerStopAfterCurrent,
    UnsupportedFormatDst,
}

/// Consecutive playback failure guard preventing infinite skip loops on missing/corrupt files.
#[derive(Debug, Default, Clone, Copy, PartialEq, Eq)]
pub struct FailureCircuitBreaker {
    consecutive_failures: u8,
}

impl FailureCircuitBreaker {
    pub const fn new() -> Self {
        Self {
            consecutive_failures: 0,
        }
    }

    pub const fn count(&self) -> u8 {
        self.consecutive_failures
    }

    pub fn record_success(&mut self) {
        self.consecutive_failures = 0;
    }

    /// Records a track failure and returns `true` once the 3-failure breaker trips.
    pub fn record_failure(&mut self) -> bool {
        self.consecutive_failures = self.consecutive_failures.saturating_add(1);
        self.consecutive_failures >= CIRCUIT_BREAKER_THRESHOLD
    }
}

/// Unified domain error code taxonomy for FFI responses.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum WindChimeError {
    InvalidArgument(String),
    NotFound(String),
    UnsupportedFormat(String),
    AudioBackend(String),
    Storage(String),
    Migration(String),
}

impl std::fmt::Display for WindChimeError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            Self::InvalidArgument(m) => write!(f, "invalid argument: {m}"),
            Self::NotFound(m) => write!(f, "not found: {m}"),
            Self::UnsupportedFormat(m) => write!(f, "unsupported format: {m}"),
            Self::AudioBackend(m) => write!(f, "audio backend error: {m}"),
            Self::Storage(m) => write!(f, "storage error: {m}"),
            Self::Migration(m) => write!(f, "migration error: {m}"),
        }
    }
}

impl std::error::Error for WindChimeError {}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn circuit_breaker_trips_on_third_consecutive_failure_and_resets_on_success() {
        let mut breaker = FailureCircuitBreaker::new();
        assert!(!breaker.record_failure());
        assert!(!breaker.record_failure());
        assert!(breaker.record_failure());
        assert_eq!(breaker.count(), 3);

        breaker.record_success();
        assert_eq!(breaker.count(), 0);
        assert!(!breaker.record_failure());
    }
}
