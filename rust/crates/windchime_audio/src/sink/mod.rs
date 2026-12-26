//! Platform-agnostic `AudioSink` trait and backend implementations (D8 & D11).

#[cfg(target_os = "android")]
pub mod aaudio;
#[cfg(all(not(target_os = "android"), not(target_env = "ohos")))]
pub mod cpal_sink;
#[cfg(target_env = "ohos")]
pub mod ohaudio;
#[cfg(target_os = "android")]
pub mod opensles;

use std::sync::Mutex;

use windchime_dsp::AudioSpec;

static LAST_OPEN_ERROR: Mutex<Option<String>> = Mutex::new(None);

/// Records the most recent platform output-stream open failure for diagnostics.
pub fn record_open_error(message: String) {
    if let Ok(mut slot) = LAST_OPEN_ERROR.lock() {
        *slot = Some(message);
    }
}

/// Returns the most recent platform output-stream open failure, if any.
pub fn last_open_error() -> Option<String> {
    LAST_OPEN_ERROR.lock().ok().and_then(|slot| slot.clone())
}

use crate::ring::RealtimeConsumer;

/// System audio-focus transition surfaced by the platform output stream.
///
/// Mirrors the legacy HarmonyOS `AVPlayer.audioInterrupt` contract so the engine can
/// pause on a foreign focus grab (video player, call, navigation) and resume afterwards
/// without ever fighting the other app for the media foreground.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum FocusEvent {
    /// Transient focus loss (phone call, short video/voice): pause and auto-resume when regained.
    TransientPause,
    /// Permanent focus loss or output device removed: pause and do NOT auto-resume.
    PermanentPause,
    /// Focus regained after transient loss.
    Resume,
    /// Duck output gain temporarily (navigation / notification chime).
    Duck,
    /// Restore full output gain after ducking.
    Unduck,
}

/// Drains one pending audio-focus transition emitted by the native renderer, if any.
#[cfg(target_env = "ohos")]
pub fn take_pending_focus_event() -> Option<FocusEvent> {
    ohaudio::take_pending_focus_event()
}

/// Drains one pending audio-focus transition emitted by the native renderer, if any.
#[cfg(not(target_env = "ohos"))]
pub fn take_pending_focus_event() -> Option<FocusEvent> {
    None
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
    /// HarmonyOS / OpenHarmony native low-latency renderer via `libohaudio.so`.
    OhAudio,
    /// Headless sink for automated unit tests and offline verification.
    Null,
}

impl AudioBackendKind {
    pub const fn to_u8(self) -> u8 {
        match self {
            Self::AAudio => 0,
            Self::OpenSlEs => 1,
            Self::AudioTrack => 2,
            Self::CpalDesktop => 3,
            Self::OhAudio => 5,
            Self::Null => 4,
        }
    }

    pub const fn from_u8(v: u8) -> Self {
        match v {
            0 => Self::AAudio,
            1 => Self::OpenSlEs,
            2 => Self::AudioTrack,
            3 => Self::CpalDesktop,
            5 => Self::OhAudio,
            _ => Self::Null,
        }
    }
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

/// Normalizes a decoded PCM sample rate into the optimal hardware target sample rate
/// for direct Hi-Fi output without unnecessary Android SRC:
///
/// - Preserves standard & Hi-Res rates (`>= 44.1 kHz`: `44.1 / 48 / 88.2 / 96 / 176.4 / 192 / 352.8 / 384 kHz`).
/// - Upsamples sub-CD rates cleanly within the same clock family (`22.05 / 11.025 kHz -> 44.1 kHz`,
///   `32 / 24 / 16 / 8 kHz -> 48 kHz`) so Hi-Fi DACs are never asked for legacy telephony rates.
pub fn normalize_target_sample_rate(source_hz: u32) -> u32 {
    if source_hz == 0 {
        return 48_000;
    }
    if source_hz < 44_100 {
        if 44_100 % source_hz == 0 {
            return 44_100;
        }
        return 48_000;
    }
    source_hz
}

/// Builds an ordered list of candidate hardware output sample rates for stream opening,
/// strictly preferring exact native rate first, then exact 2:1 integer divisors within the
/// **same clock family** (`44.1 kHz` vs `48 kHz`), and finally universal `48 kHz` fallback.
///
/// Examples:
/// - `44_100` -> `[44_100, 48_000]`
/// - `88_200` -> `[88_200, 44_100, 48_000]`
/// - `96_000` -> `[96_000, 48_000]`
/// - `176_400` -> `[176_400, 88_200, 44_100, 48_000]`
/// - `192_000` -> `[192_000, 96_000, 48_000]`
/// - `352_800` -> `[352_800, 176_400, 88_200, 44_100, 48_000]`
/// - `384_000` -> `[384_000, 192_000, 96_000, 48_000]`
pub fn candidate_output_sample_rates(requested_hz: u32) -> Vec<u32> {
    let target = normalize_target_sample_rate(requested_hz);
    let mut rates = Vec::with_capacity(6);
    let mut push_unique = |sr: u32| {
        if sr >= 44_100 && !rates.contains(&sr) {
            rates.push(sr);
        }
    };

    if target <= 384_000 {
        push_unique(target);
    }

    let mut cur = target;
    while cur >= 88_200 && cur.is_multiple_of(2) {
        cur /= 2;
        if cur <= 384_000 {
            push_unique(cur);
        }
    }

    // If `target` was an exotic rate > 384 kHz or odd multiple, add same clock family anchor
    if target.is_multiple_of(44_100) {
        push_unique(44_100);
    }
    push_unique(48_000);
    rates
}

/// Active streaming hardware sink attached to a [`RealtimeConsumer`].
pub trait RealtimeOutputStream: Send {
    fn backend_kind(&self) -> AudioBackendKind;
    fn actual_sample_rate_hz(&self) -> u32;

    /// Last target sample rate requested for this hardware stream (may differ from
    /// [`Self::actual_sample_rate_hz`] on fixed-rate Bluetooth/speaker routes).
    fn requested_sample_rate_hz(&self) -> u32 {
        self.actual_sample_rate_hz()
    }

    fn start(&mut self) -> Result<(), AudioSinkError>;
    fn pause(&mut self) -> Result<(), AudioSinkError>;
    fn stop(&mut self) -> Result<(), AudioSinkError>;

    /// Discards audio the OS has already prefetched but not played, keeping the stream
    /// running (used on seek so pre-seek audio is never heard, without a stop/start gap).
    fn flush(&mut self) -> Result<(), AudioSinkError> {
        Ok(())
    }

    /// True if the OS has disconnected or invalidated the hardware audio stream
    /// (e.g. phone call interruption, Bluetooth/headset route change, exclusive focus hijack).
    fn is_disconnected(&self) -> bool {
        false
    }

    /// Ensures the underlying hardware stream is started and healthy, automatically
    /// reopening a fresh stream if disconnected, and returns the live sample rate.
    fn ensure_running(&mut self) -> Result<u32, AudioSinkError> {
        self.start()?;
        Ok(self.actual_sample_rate_hz())
    }

    /// Reconfigures the hardware output stream to match `requested_hz` (reopening only
    /// when the requested rate changed or the stream disconnected), returning the live
    /// OS-negotiated sample rate (D8).
    fn reconfigure_sample_rate(&mut self, requested_hz: u32) -> Result<u32, AudioSinkError> {
        let _ = requested_hz;
        self.ensure_running()
    }

    /// Forces a clean close + reopen of the hardware stream while preserving the
    /// bound [`RealtimeConsumer`], returning the newly negotiated sample rate.
    fn recover_stream(&mut self) -> Result<u32, AudioSinkError> {
        self.ensure_running()
    }

    /// Cleanly tears down this hardware stream and returns the bound [`RealtimeConsumer`]
    /// so the audio engine can seamlessly hot-switch output backends (e.g. AAudio <-> OpenSL ES).
    fn into_consumer(self: Box<Self>) -> Option<RealtimeConsumer> {
        None
    }
}

/// Returns `true` when AAudio is supported on the running OS (Android 8.0+ / API 26+
/// with `libaaudio.so` loadable at runtime; returns `false` on Android 7 / API 24–25).
pub fn is_aaudio_supported_on_device() -> bool {
    #[cfg(target_os = "android")]
    {
        aaudio::is_aaudio_available()
    }
    #[cfg(not(target_os = "android"))]
    {
        true
    }
}

/// Returns the default native Android output backend (`AAudio` on API 26+, `OpenSlEs` on Android 7).
pub fn default_android_backend() -> AudioBackendKind {
    if is_aaudio_supported_on_device() {
        AudioBackendKind::AAudio
    } else {
        AudioBackendKind::OpenSlEs
    }
}

/// Opens the native hardware output stream for the current platform using the requested
/// preferred backend (`AAudio` default on Android 8+, `OpenSL ES` on Android 7 or fallback).
pub fn open_platform_stream_with_backend(
    preferred: AudioBackendKind,
    requested_sample_rate_hz: u32,
    consumer: RealtimeConsumer,
) -> Result<Box<dyn RealtimeOutputStream>, (AudioSinkError, RealtimeConsumer)> {
    #[cfg(target_os = "android")]
    {
        let effective = if preferred == AudioBackendKind::OpenSlEs || !aaudio::is_aaudio_available()
        {
            AudioBackendKind::OpenSlEs
        } else {
            AudioBackendKind::AAudio
        };
        match effective {
            AudioBackendKind::OpenSlEs => {
                match opensles::OpenSlEsOutputStream::open_or_return(
                    requested_sample_rate_hz,
                    consumer,
                ) {
                    Ok(stream) => Ok(Box::new(stream)),
                    Err((err, returned_consumer)) => {
                        if !aaudio::is_aaudio_available() {
                            return Err((err, returned_consumer));
                        }
                        // Graceful safety fallback to AAudio if OpenSL ES refuses to open on API 26+
                        let stream = aaudio::AAudioOutputStream::open_or_return(
                            requested_sample_rate_hz,
                            returned_consumer,
                        )?;
                        Ok(Box::new(stream))
                    }
                }
            }
            _ => {
                match aaudio::AAudioOutputStream::open_or_return(requested_sample_rate_hz, consumer)
                {
                    Ok(stream) => Ok(Box::new(stream)),
                    Err((_err, returned_consumer)) => {
                        // Graceful safety fallback to OpenSL ES if AAudio fails to open
                        let stream = opensles::OpenSlEsOutputStream::open_or_return(
                            requested_sample_rate_hz,
                            returned_consumer,
                        )?;
                        Ok(Box::new(stream))
                    }
                }
            }
        }
    }
    #[cfg(target_env = "ohos")]
    {
        let _ = preferred;
        match ohaudio::OHOSAudioOutputStream::open_or_return(requested_sample_rate_hz, consumer) {
            Ok(stream) => Ok(Box::new(stream)),
            Err((err, returned_consumer)) => Err((err, returned_consumer)),
        }
    }
    #[cfg(all(not(target_os = "android"), not(target_env = "ohos")))]
    {
        let _ = preferred;
        match cpal_sink::CpalOutputStream::open(requested_sample_rate_hz, consumer) {
            Ok(stream) => Ok(Box::new(stream)),
            Err((err, returned_consumer)) => Err((err, returned_consumer)),
        }
    }
}

/// Platform-preferred default output backend (OHAudio on HarmonyOS, AAudio on Android,
/// cpal on desktop development targets).
#[cfg(target_env = "ohos")]
pub const DEFAULT_BACKEND: AudioBackendKind = AudioBackendKind::OhAudio;
#[cfg(not(target_env = "ohos"))]
pub const DEFAULT_BACKEND: AudioBackendKind = AudioBackendKind::AAudio;

/// Opens the native hardware output stream for the current platform, binding `consumer`
/// directly to the real-time callback (defaults to AAudio on Android / OHAudio on HarmonyOS).
pub fn open_platform_stream(
    requested_sample_rate_hz: u32,
    consumer: RealtimeConsumer,
) -> Result<Box<dyn RealtimeOutputStream>, AudioSinkError> {
    open_platform_stream_with_backend(DEFAULT_BACKEND, requested_sample_rate_hz, consumer)
        .map_err(|(e, _)| e)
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
