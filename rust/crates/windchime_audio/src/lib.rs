//! Lock-free audio engine architecture and backend abstraction for WindChime (铃音).
//!
//! Domain layer remains strictly platform-agnostic (D10 & D11):
//! - Mainline Android 12 (API 31) targets AAudio.
//! - `AudioSink` trait preserves an explicit seam for future Android 7 (API 24)
//!   fallback backends (OpenSL ES / AudioTrack) as well as Windows desktop `cpal`.

use std::sync::atomic::{AtomicU64, Ordering};

use windchime_dsp::AudioSpec;

/// Monotonic generation identifier used to invalidate stale seek / track callbacks.
#[derive(Debug, Default)]
pub struct GenerationCounter {
    inner: AtomicU64,
}

impl GenerationCounter {
    pub const fn new(initial: u64) -> Self {
        Self {
            inner: AtomicU64::new(initial),
        }
    }

    pub fn current(&self) -> u64 {
        self.inner.load(Ordering::Acquire)
    }

    pub fn bump(&self) -> u64 {
        self.inner.fetch_add(1, Ordering::AcqRel) + 1
    }
}

/// Output backend kind exposed for diagnostics and advanced fallback settings (D3 / D11).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum AudioBackendKind {
    /// Android 8.1+ (API 27+) low-latency native output; default on API 31 mainline.
    AAudio,
    /// Reserved fallback seam for future Android 7 (API 24) compatibility branch.
    OpenSlEs,
    /// Reserved Java/JNI fallback seam for compatibility devices.
    AudioTrack,
    /// Desktop development target (Windows WASAPI via cpal).
    CpalDesktop,
    /// Headless sink for automated unit tests and offline verification.
    Null,
}

/// Errors returned by an [`AudioSink`] implementation.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum AudioSinkError {
    NotOpened,
    UnsupportedSpec(AudioSpec),
    BackendFailure(String),
}

impl std::fmt::Display for AudioSinkError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            Self::NotOpened => write!(f, "audio sink has not been opened"),
            Self::UnsupportedSpec(spec) => write!(
                f,
                "unsupported audio spec: {} Hz / {} ch / {}-bit",
                spec.sample_rate_hz, spec.channels, spec.bit_depth
            ),
            Self::BackendFailure(msg) => write!(f, "audio backend failure: {msg}"),
        }
    }
}

impl std::error::Error for AudioSinkError {}

/// Platform-agnostic audio output sink contract (D8 & D11).
///
/// Implementations MUST uphold the real-time audio callback rule:
/// zero locks, zero heap allocations, zero I/O, and zero FFI calls on the audio thread.
pub trait AudioSink: Send {
    fn backend_kind(&self) -> AudioBackendKind;
    fn open(&mut self, requested: AudioSpec) -> Result<AudioSpec, AudioSinkError>;
    fn start(&mut self) -> Result<(), AudioSinkError>;
    fn pause(&mut self) -> Result<(), AudioSinkError>;
    fn stop(&mut self) -> Result<(), AudioSinkError>;

    /// Reports the actual hardware/mixer output sample rate negotiated by the OS (D8).
    fn actual_sample_rate_hz(&self) -> Option<u32>;

    /// Cumulative real-time buffer underrun (xrun) counter observed inside the callback.
    fn xrun_count(&self) -> u64;
}

/// Headless sink implementation used by cross-platform unit tests.
#[derive(Debug, Default)]
pub struct NullAudioSink {
    opened_spec: Option<AudioSpec>,
    running: bool,
    xruns: u64,
}

impl NullAudioSink {
    pub fn is_running(&self) -> bool {
        self.running
    }
}

impl AudioSink for NullAudioSink {
    fn backend_kind(&self) -> AudioBackendKind {
        AudioBackendKind::Null
    }

    fn open(&mut self, requested: AudioSpec) -> Result<AudioSpec, AudioSinkError> {
        if requested.sample_rate_hz == 0 || requested.channels == 0 {
            return Err(AudioSinkError::UnsupportedSpec(requested));
        }
        self.opened_spec = Some(requested);
        self.running = false;
        Ok(requested)
    }

    fn start(&mut self) -> Result<(), AudioSinkError> {
        if self.opened_spec.is_none() {
            return Err(AudioSinkError::NotOpened);
        }
        self.running = true;
        Ok(())
    }

    fn pause(&mut self) -> Result<(), AudioSinkError> {
        self.running = false;
        Ok(())
    }

    fn stop(&mut self) -> Result<(), AudioSinkError> {
        self.running = false;
        self.opened_spec = None;
        Ok(())
    }

    fn actual_sample_rate_hz(&self) -> Option<u32> {
        self.opened_spec.map(|s| s.sample_rate_hz)
    }

    fn xrun_count(&self) -> u64 {
        self.xruns
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn generation_counter_increments_monotonically() {
        let gen = GenerationCounter::new(0);
        assert_eq!(gen.current(), 0);
        assert_eq!(gen.bump(), 1);
        assert_eq!(gen.bump(), 2);
        assert_eq!(gen.current(), 2);
    }

    #[test]
    fn null_sink_lifecycle_and_sample_rate_reporting() {
        let mut sink = NullAudioSink::default();
        assert_eq!(sink.backend_kind(), AudioBackendKind::Null);
        assert_eq!(sink.start(), Err(AudioSinkError::NotOpened));

        let spec = AudioSpec::new(96_000, 2, 24);
        let negotiated = sink.open(spec).expect("valid spec should open");
        assert_eq!(negotiated, spec);
        assert_eq!(sink.actual_sample_rate_hz(), Some(96_000));

        sink.start().expect("start should succeed after open");
        assert!(sink.is_running());
        assert_eq!(sink.xrun_count(), 0);

        sink.pause().expect("pause should succeed");
        assert!(!sink.is_running());

        sink.stop().expect("stop should succeed");
        assert_eq!(sink.actual_sample_rate_hz(), None);
    }
}
