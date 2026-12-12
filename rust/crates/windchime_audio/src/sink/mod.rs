//! Platform-agnostic `AudioSink` trait and backend implementations (D8 & D11).

#[cfg(target_os = "android")]
pub mod aaudio;
#[cfg(target_os = "android")]
pub mod opensl;
#[cfg(not(target_os = "android"))]
pub mod cpal_sink;

use windchime_dsp::AudioSpec;

use crate::ring::RealtimeConsumer;

/// Output backend kind exposed for diagnostics and advanced fallback settings (D3 / D11).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum AudioBackendKind {
    /// Android 8.1+ (API 26+) native low-latency output; loaded dynamically at runtime.
    AAudio,
    /// Android 7.0 (API 24) fallback output through OpenSL ES 1.0.1.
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

/// Active streaming hardware sink attached to a [`RealtimeConsumer`].
pub trait RealtimeOutputStream: Send {
    fn backend_kind(&self) -> AudioBackendKind;
    fn actual_sample_rate_hz(&self) -> u32;
    fn start(&mut self) -> Result<(), AudioSinkError>;
    fn pause(&mut self) -> Result<(), AudioSinkError>;
    fn stop(&mut self) -> Result<(), AudioSinkError>;
}

/// Opens the native hardware output stream for the current platform, binding `consumer`
/// directly to the real-time callback.
pub fn open_platform_stream(
    requested_sample_rate_hz: u32,
    consumer: RealtimeConsumer,
) -> Result<Box<dyn RealtimeOutputStream>, AudioSinkError> {
    #[cfg(target_os = "android")]
    {
        // Android 8.1+ (API 26) ships libaaudio.so; Android 7.0 only has OpenSL ES.
        // `is_available()` resolves the AAudio symbols through dlopen, so the produced
        // `.so` does not statically depend on a library missing on API 24.
        if aaudio::AAudioOutputStream::is_available() {
            let stream = aaudio::AAudioOutputStream::open(requested_sample_rate_hz, consumer)?;
            return Ok(Box::new(stream));
        }
        let stream = opensl::OpenSlEsOutputStream::open(requested_sample_rate_hz, consumer)?;
        Ok(Box::new(stream))
    }
    #[cfg(not(target_os = "android"))]
    {
        let stream = cpal_sink::CpalOutputStream::open(requested_sample_rate_hz, consumer)?;
        Ok(Box::new(stream))
    }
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
