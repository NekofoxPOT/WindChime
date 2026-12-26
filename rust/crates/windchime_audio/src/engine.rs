//! Three-stage lock-free WindChime audio playback engine (doc/04 §2.2, G1).
//!
//! Architecture:
//! `[Control API] --mpsc--> [Decode + Resample + 10-Band EQ Thread] --rtrb SPSC--> [RT Callback]`
//!
//! - Seek bumps `generation_id`, flushes ring buffer & resets resampler/EQ delay lines.
//! - Gapless preloads the queued next track when remaining duration drops below `< 3s`.
//! - Supports both live platform streams (AAudio / cpal) and headless pull consumers for tests.

use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU32, AtomicU64, AtomicU8, Ordering};
use std::sync::mpsc::{self, Receiver, Sender};
use std::sync::{Arc, Mutex};
use std::thread::{self, JoinHandle};
use std::time::{Duration, Instant};

use rtrb::Producer;
use windchime_dsp::{EqBand, FilterKind, StereoResampler, TenBandEqChain};

use crate::decoder::{open_decoder, AudioDecoder, DecodeOutcome};
use crate::ring::{
    create_realtime_channel, RealtimeConsumer, RealtimeSharedState, DEFAULT_RING_SAMPLES,
};
use crate::sink::{
    normalize_target_sample_rate, open_platform_stream_with_backend, AudioBackendKind,
    RealtimeOutputStream, DEFAULT_BACKEND,
};

/// Remaining-duration threshold triggering Gapless next-track pre-open (< 3s, doc/04 §2.3).
pub const GAPLESS_PRELOAD_THRESHOLD_MS: u64 = 3_000;

/// Events emitted asynchronously from the decode thread back to application orchestration.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum AudioEngineEvent {
    TrackStarted {
        generation_id: u64,
        source_sample_rate_hz: u32,
        output_sample_rate_hz: u32,
        duration_ms: u64,
    },
    TrackEnded {
        generation_id: u64,
        gapless_transitioned: bool,
    },
    TrackError {
        generation_id: u64,
        message: String,
    },
}

#[derive(Debug)]
enum EngineCommand {
    LoadAndPlay {
        path: PathBuf,
        generation_id: u64,
        start_ms: u64,
        pos_seq: u64,
    },
    PreloadNext {
        path: Option<PathBuf>,
        next_generation_id: u64,
    },
    Play,
    Pause,
    Stop {
        pos_seq: u64,
    },
    Seek {
        position_ms: u64,
        generation_id: u64,
        pos_seq: u64,
    },
    SetVolume(f32),
    SetDsdEnabled(bool),
    SetEqEnabled(bool),
    SetEqBand {
        index: usize,
        kind: FilterKind,
        band: EqBand,
    },
    SwitchBackend(AudioBackendKind),
    Shutdown,
}

/// Runtime telemetry snapshot read lock-free via atomics.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct AudioEngineSnapshot {
    pub backend: AudioBackendKind,
    pub is_playing: bool,
    pub source_sample_rate_hz: u32,
    pub output_sample_rate_hz: u32,
    pub position_ms: u64,
    pub duration_ms: u64,
    pub xrun_count: u64,
    /// `true` while an async `Seek`/`LoadAndPlay`/`Stop` has not yet been applied by the decode thread.
    pub position_pending: bool,
    /// `true` while pre-buffering audio before flipping the real-time playback gate on.
    pub is_starting: bool,
}

/// Lock-free WindChime audio engine handle (`Send + Sync`).
pub struct AudioEngine {
    cmd_tx: Mutex<Sender<EngineCommand>>,
    shared: Arc<RealtimeSharedState>,
    source_sr: Arc<AtomicU32>,
    duration_ms: Arc<AtomicU64>,
    base_position_ms: Arc<AtomicU64>,
    issued_pos_seq: Arc<AtomicU64>,
    applied_pos_seq: Arc<AtomicU64>,
    pending_position_ms: Arc<AtomicU64>,
    backend_kind: Arc<AtomicU8>,
    worker: Mutex<Option<JoinHandle<()>>>,
}

impl AudioEngine {
    /// Spawns a live platform audio engine using the default backend (OHAudio on HarmonyOS,
    /// AAudio on Android 8+, OpenSL ES on Android 7, cpal on desktop).
    pub fn spawn_platform<F>(on_event: F) -> Self
    where
        F: Fn(AudioEngineEvent) + Send + 'static,
    {
        let preferred = if cfg!(target_env = "ohos") {
            DEFAULT_BACKEND
        } else {
            crate::sink::default_android_backend()
        };
        Self::spawn_platform_with_backend(preferred, on_event)
    }

    /// Spawns a live platform audio engine with the requested output backend (`AAudio` or `OpenSL ES` on Android).
    /// Falls back cleanly to headless mode if no audio output device exists (e.g. CI).
    pub fn spawn_platform_with_backend<F>(preferred: AudioBackendKind, on_event: F) -> Self
    where
        F: Fn(AudioEngineEvent) + Send + 'static,
    {
        let (producer, consumer, shared) = create_realtime_channel(DEFAULT_RING_SAMPLES, 48_000);
        let (backend_kind, output_stream, actual_sr) =
            match open_platform_stream_with_backend(preferred, 48_000, consumer) {
                Ok(stream) => {
                    let kind = stream.backend_kind();
                    let sr = stream.actual_sample_rate_hz();
                    // Defer starting hardware output until the first track is loaded/played so
                    // we never flash 48 kHz on Hi-Fi DACs before knowing the track's native rate.
                    (kind, Some(stream), sr)
                }
                Err((err, _consumer)) => {
                    crate::sink::record_open_error(err.to_string());
                    (AudioBackendKind::Null, None, 48_000)
                }
            };
        shared.set_output_sample_rate_hz(actual_sr);
        Self::spawn_with_producer(producer, shared, backend_kind, output_stream, on_event)
    }

    #[cfg(test)]
    pub(crate) fn spawn_with_stream_for_test<F>(
        initial_sample_rate_hz: u32,
        make_stream: impl FnOnce(RealtimeConsumer) -> Box<dyn RealtimeOutputStream>,
        on_event: F,
    ) -> Self
    where
        F: Fn(AudioEngineEvent) + Send + 'static,
    {
        let (producer, consumer, shared) =
            create_realtime_channel(DEFAULT_RING_SAMPLES, initial_sample_rate_hz);
        let stream = make_stream(consumer);
        let kind = stream.backend_kind();
        let sr = stream.actual_sample_rate_hz();
        shared.set_output_sample_rate_hz(sr);
        Self::spawn_with_producer(producer, shared, kind, Some(stream), on_event)
    }

    /// Spawns a deterministic headless engine returning the [`RealtimeConsumer`] for
    /// unit tests (0-xrun verification, 100 random seeks, gapless continuity verification).
    pub fn spawn_headless<F>(output_sample_rate_hz: u32, on_event: F) -> (Self, RealtimeConsumer)
    where
        F: Fn(AudioEngineEvent) + Send + 'static,
    {
        let (producer, consumer, shared) =
            create_realtime_channel(DEFAULT_RING_SAMPLES, output_sample_rate_hz);
        shared.set_output_sample_rate_hz(output_sample_rate_hz);
        let engine =
            Self::spawn_with_producer(producer, shared, AudioBackendKind::Null, None, on_event);
        (engine, consumer)
    }

    fn spawn_with_producer<F>(
        producer: Producer<f32>,
        shared: Arc<RealtimeSharedState>,
        backend_kind: AudioBackendKind,
        output_stream: Option<Box<dyn RealtimeOutputStream>>,
        on_event: F,
    ) -> Self
    where
        F: Fn(AudioEngineEvent) + Send + 'static,
    {
        let (cmd_tx, cmd_rx) = mpsc::channel();
        let source_sr = Arc::new(AtomicU32::new(0));
        let duration_ms = Arc::new(AtomicU64::new(0));
        let base_position_ms = Arc::new(AtomicU64::new(0));
        let issued_pos_seq = Arc::new(AtomicU64::new(0));
        let applied_pos_seq = Arc::new(AtomicU64::new(0));
        let pending_position_ms = Arc::new(AtomicU64::new(0));
        let backend_atomic = Arc::new(AtomicU8::new(backend_kind.to_u8()));

        let worker_shared = Arc::clone(&shared);
        let worker_source_sr = Arc::clone(&source_sr);
        let worker_duration = Arc::clone(&duration_ms);
        let worker_base_pos = Arc::clone(&base_position_ms);
        let worker_applied_pos_seq = Arc::clone(&applied_pos_seq);
        let worker_backend = Arc::clone(&backend_atomic);

        let worker = thread::Builder::new()
            .name("windchime-decode".to_string())
            .spawn(move || {
                run_decode_loop(
                    cmd_rx,
                    producer,
                    worker_shared,
                    worker_source_sr,
                    worker_duration,
                    worker_base_pos,
                    worker_applied_pos_seq,
                    worker_backend,
                    output_stream,
                    on_event,
                );
            })
            .expect("failed to spawn windchime-decode thread");

        Self {
            cmd_tx: Mutex::new(cmd_tx),
            shared,
            source_sr,
            duration_ms,
            base_position_ms,
            issued_pos_seq,
            applied_pos_seq,
            pending_position_ms,
            backend_kind: backend_atomic,
            worker: Mutex::new(Some(worker)),
        }
    }

    fn send_cmd(&self, cmd: EngineCommand) {
        if let Ok(tx) = self.cmd_tx.lock() {
            let _ = tx.send(cmd);
        }
    }

    fn reserve_pos_seq(&self, target_ms: u64) -> u64 {
        self.pending_position_ms.store(target_ms, Ordering::Release);
        self.issued_pos_seq.fetch_add(1, Ordering::AcqRel) + 1
    }

    pub fn load_and_play(&self, path: &Path, generation_id: u64, start_ms: u64) {
        let pos_seq = self.reserve_pos_seq(start_ms);
        self.send_cmd(EngineCommand::LoadAndPlay {
            path: path.to_path_buf(),
            generation_id,
            start_ms,
            pos_seq,
        });
    }

    pub fn preload_next(&self, path: Option<PathBuf>, next_generation_id: u64) {
        self.send_cmd(EngineCommand::PreloadNext {
            path,
            next_generation_id,
        });
    }

    pub fn play(&self) {
        self.send_cmd(EngineCommand::Play);
    }

    pub fn pause(&self) {
        self.send_cmd(EngineCommand::Pause);
    }

    pub fn stop(&self) {
        let pos_seq = self.reserve_pos_seq(0);
        self.send_cmd(EngineCommand::Stop { pos_seq });
    }

    pub fn seek(&self, position_ms: u64, generation_id: u64) {
        let pos_seq = self.reserve_pos_seq(position_ms);
        self.send_cmd(EngineCommand::Seek {
            position_ms,
            generation_id,
            pos_seq,
        });
    }

    pub fn set_volume(&self, volume: f32) {
        self.shared.set_volume(volume);
        self.send_cmd(EngineCommand::SetVolume(volume));
    }

    pub fn set_dsd_enabled(&self, enabled: bool) {
        self.send_cmd(EngineCommand::SetDsdEnabled(enabled));
    }

    pub fn set_eq_enabled(&self, enabled: bool) {
        self.send_cmd(EngineCommand::SetEqEnabled(enabled));
    }

    pub fn set_eq_band(&self, index: usize, kind: FilterKind, band: EqBand) {
        self.send_cmd(EngineCommand::SetEqBand { index, kind, band });
    }

    /// Seamlessly hot-switches the live hardware output backend (e.g. AAudio <-> OpenSL ES)
    /// without losing the current track, queue, or playback position.
    pub fn switch_backend(&self, preferred: AudioBackendKind) {
        self.send_cmd(EngineCommand::SwitchBackend(preferred));
    }

    /// Lock-free telemetry snapshot (safe to call from any thread at 5Hz+).
    pub fn snapshot(&self) -> AudioEngineSnapshot {
        let out_sr = self.shared.output_sample_rate_hz();
        let issued = self.issued_pos_seq.load(Ordering::Acquire);
        let applied = self.applied_pos_seq.load(Ordering::Acquire);
        let position_pending = issued != applied;
        let dur = self.duration_ms.load(Ordering::Acquire);
        let pos = if position_pending {
            self.pending_position_ms.load(Ordering::Acquire)
        } else {
            let played_ms = self
                .shared
                .played_frames()
                .saturating_mul(1_000)
                .checked_div(u64::from(out_sr))
                .unwrap_or(0);
            self.base_position_ms
                .load(Ordering::Acquire)
                .saturating_add(played_ms)
        };
        let clamped_pos = if dur > 0 { pos.min(dur) } else { pos };

        AudioEngineSnapshot {
            backend: AudioBackendKind::from_u8(self.backend_kind.load(Ordering::Acquire)),
            is_playing: self.shared.is_playing(),
            source_sample_rate_hz: self.source_sr.load(Ordering::Acquire),
            output_sample_rate_hz: out_sr,
            position_ms: clamped_pos,
            duration_ms: dur,
            xrun_count: self.shared.xrun_count(),
            position_pending,
            is_starting: self.shared.is_starting(),
        }
    }
}

impl Drop for AudioEngine {
    fn drop(&mut self) {
        self.shared.set_playing(false);
        self.send_cmd(EngineCommand::Shutdown);
        if let Ok(mut guard) = self.worker.lock() {
            if let Some(handle) = guard.take() {
                let _ = handle.join();
            }
        }
    }
}

struct PreloadedTrack {
    decoder: Box<dyn AudioDecoder>,
    generation_id: u64,
}

#[allow(clippy::too_many_arguments)]
fn run_decode_loop<F>(
    cmd_rx: Receiver<EngineCommand>,
    mut producer: Producer<f32>,
    shared: Arc<RealtimeSharedState>,
    source_sr: Arc<AtomicU32>,
    duration_ms: Arc<AtomicU64>,
    base_position_ms: Arc<AtomicU64>,
    applied_pos_seq: Arc<AtomicU64>,
    backend_kind: Arc<AtomicU8>,
    mut output_stream: Option<Box<dyn RealtimeOutputStream>>,
    on_event: F,
) where
    F: Fn(AudioEngineEvent),
{
    let out_sr = shared.output_sample_rate_hz();
    let mut desired_output_sr: u32 = out_sr;
    let mut dsd_enabled = true;
    let mut eq = TenBandEqChain::new_flat(out_sr);
    let mut decoder: Option<Box<dyn AudioDecoder>> = None;
    let mut decoder_eof = false;
    let mut pending_drain_eof: Option<u64> = None;
    let mut pending_start_play = false;
    let mut resampler = StereoResampler::new(out_sr, out_sr);
    let mut active_gen: u64 = 0;

    let mut queued_next_path: Option<(PathBuf, u64)> = None;
    let mut preloaded_next: Option<PreloadedTrack> = None;

    let mut raw_pcm: Vec<f32> = Vec::with_capacity(8_192);
    let mut pending_out: Vec<f32> = Vec::with_capacity(16_384);
    let mut pending_offset: usize = 0;

    let mut total_written_samples: u64 = 0;

    // Hardware stream lifecycle & self-healing watchdog (fixes post-call / short-video / route-switch hangs!)
    // Starts paused on cold boot until first LoadAndPlay / Play runs.
    let mut hardware_paused = output_stream.is_some();
    let mut paused_since: Option<Instant> = None;
    let mut last_watchdog_check = Instant::now();
    let mut last_observed_frames = shared.played_frames();
    let mut last_observed_cb_ticks = shared.callback_ticks();
    let mut stalled_since: Option<Instant> = None;
    let mut last_recover_attempt: Option<Instant> = None;
    // Set when the OS audio focus was stolen by another app, so we only auto-resume once
    // the system explicitly hands the focus back.
    let mut focus_resume_pending = false;

    let apply_output_sample_rate =
        |new_sr: u32,
         fold_progress: bool,
         shared: &Arc<RealtimeSharedState>,
         base_position_ms: &Arc<AtomicU64>,
         resampler: &mut StereoResampler,
         eq: &mut TenBandEqChain,
         decoder: &Option<Box<dyn AudioDecoder>>,
         last_observed_frames: &mut u64| {
            let old_sr = shared.output_sample_rate_hz();
            if new_sr == old_sr {
                return;
            }
            if fold_progress {
                let elapsed_ms = shared
                    .played_frames()
                    .saturating_mul(1_000)
                    .checked_div(u64::from(old_sr))
                    .unwrap_or(0);
                if elapsed_ms > 0 {
                    let prev = base_position_ms.load(Ordering::Acquire);
                    base_position_ms.store(prev.saturating_add(elapsed_ms), Ordering::Release);
                }
                shared.reset_played_frames(0);
                *last_observed_frames = 0;
            }
            shared.set_output_sample_rate_hz(new_sr);
            eq.set_sample_rate(new_sr);
            if let Some(dec) = decoder.as_ref() {
                *resampler = StereoResampler::new(dec.output_spec().sample_rate_hz, new_sr);
            }
        };

    let ensure_hardware_running = |output_stream: &mut Option<Box<dyn RealtimeOutputStream>>,
                                   shared: &Arc<RealtimeSharedState>,
                                   base_position_ms: &Arc<AtomicU64>,
                                   resampler: &mut StereoResampler,
                                   eq: &mut TenBandEqChain,
                                   decoder: &Option<Box<dyn AudioDecoder>>,
                                   hardware_paused: &mut bool,
                                   paused_since: &mut Option<Instant>,
                                   last_observed_frames: &mut u64,
                                   last_observed_cb_ticks: &mut u64,
                                   target_sr_override: Option<u32>,
                                   force_recover: bool| {
        *paused_since = None;
        if let Some(stream) = output_stream.as_mut() {
            let res = if let Some(req_sr) = target_sr_override {
                if force_recover {
                    let _ = stream.reconfigure_sample_rate(req_sr);
                    stream.recover_stream()
                } else {
                    stream.reconfigure_sample_rate(req_sr)
                }
            } else if force_recover || stream.is_disconnected() {
                stream.recover_stream()
            } else {
                stream.ensure_running()
            };
            if let Ok(new_sr) = res {
                *hardware_paused = false;
                *last_observed_cb_ticks = shared.callback_ticks();
                apply_output_sample_rate(
                    new_sr,
                    target_sr_override.is_none(),
                    shared,
                    base_position_ms,
                    resampler,
                    eq,
                    decoder,
                    last_observed_frames,
                );
            }
        }
    };

    loop {
    // System audio-focus coexistence (HarmonyOS OHAudio interrupt/device callbacks / Android seam):
        // yield to whichever app just grabbed the focus (video, call, navigation) instead of
        // fighting it, resume only on transient loss recovery, and duck/unduck gain smoothly.
        while let Some(focus) = crate::sink::take_pending_focus_event() {
            match focus {
                crate::sink::FocusEvent::TransientPause => {
                    if shared.is_playing() || pending_start_play {
                        focus_resume_pending = true;
                        pending_start_play = false;
                        shared.set_starting(false);
                        stalled_since = None;
                        shared.set_playing(false);
                        paused_since = Some(Instant::now());
                    }
                }
                crate::sink::FocusEvent::PermanentPause => {
                    focus_resume_pending = false;
                    pending_start_play = false;
                    shared.set_starting(false);
                    stalled_since = None;
                    shared.set_playing(false);
                    shared.set_duck_gain(1.0);
                    paused_since = Some(Instant::now());
                }
                crate::sink::FocusEvent::Resume => {
                    if focus_resume_pending {
                        focus_resume_pending = false;
                        shared.set_duck_gain(1.0);
                        if decoder.is_some() {
                            pending_start_play = false;
                            shared.set_starting(false);
                            ensure_hardware_running(
                                &mut output_stream,
                                &shared,
                                &base_position_ms,
                                &mut resampler,
                                &mut eq,
                                &decoder,
                                &mut hardware_paused,
                                &mut paused_since,
                                &mut last_observed_frames,
                                &mut last_observed_cb_ticks,
                                None,
                                false,
                            );
                            stalled_since = None;
                            last_observed_frames = shared.played_frames();
                            last_observed_cb_ticks = shared.callback_ticks();
                            shared.set_playing(true);
                        }
                    }
                }
                crate::sink::FocusEvent::Duck => {
                    shared.set_duck_gain(0.3);
                }
                crate::sink::FocusEvent::Unduck => {
                    shared.set_duck_gain(1.0);
                }
            }
        }

        // Process all pending control commands without blocking when actively decoding
        let mut drain_cmds = || -> bool {
            loop {
                let actively_decoding = decoder.is_some()
                    && !decoder_eof
                    && (shared.is_playing() || pending_start_play);
                let cmd = if actively_decoding {
                    match cmd_rx.try_recv() {
                        Ok(c) => c,
                        Err(mpsc::TryRecvError::Empty) => return true,
                        Err(mpsc::TryRecvError::Disconnected) => return false,
                    }
                } else {
                    match cmd_rx.recv_timeout(Duration::from_millis(10)) {
                        Ok(c) => c,
                        Err(mpsc::RecvTimeoutError::Timeout) => return true,
                        Err(mpsc::RecvTimeoutError::Disconnected) => return false,
                    }
                };

                match cmd {
                    EngineCommand::Shutdown => return false,
                    EngineCommand::SetVolume(v) => shared.set_volume(v),
                    EngineCommand::SetDsdEnabled(en) => dsd_enabled = en,
                    EngineCommand::SetEqEnabled(en) => eq.set_enabled(en),
                    EngineCommand::SetEqBand { index, kind, band } => {
                        eq.set_band(index, kind, band);
                    }
                    EngineCommand::SwitchBackend(preferred) => {
                        let should_switch = output_stream.as_ref().is_some_and(|s| {
                            let cur = s.backend_kind();
                            cur != preferred
                                && matches!(
                                    cur,
                                    AudioBackendKind::AAudio | AudioBackendKind::OpenSlEs
                                )
                        });
                        if should_switch {
                            if let Some(old_stream) = output_stream.take() {
                                let was_playing = shared.is_playing() || pending_start_play;
                                let target_sr = desired_output_sr;
                                match old_stream.into_consumer() {
                                    Some(consumer) => {
                                        match open_platform_stream_with_backend(
                                            preferred, target_sr, consumer,
                                        ) {
                                            Ok(mut new_stream) => {
                                                let live_kind = new_stream.backend_kind();
                                                let new_sr = new_stream.actual_sample_rate_hz();
                                                backend_kind
                                                    .store(live_kind.to_u8(), Ordering::Release);
                                                apply_output_sample_rate(
                                                    new_sr,
                                                    true,
                                                    &shared,
                                                    &base_position_ms,
                                                    &mut resampler,
                                                    &mut eq,
                                                    &decoder,
                                                    &mut last_observed_frames,
                                                );
                                                if was_playing {
                                                    let _ = new_stream.start();
                                                    hardware_paused = false;
                                                    paused_since = None;
                                                } else {
                                                    hardware_paused = true;
                                                    paused_since = None;
                                                }
                                                stalled_since = None;
                                                last_observed_frames = shared.played_frames();
                                                last_observed_cb_ticks = shared.callback_ticks();
                                                output_stream = Some(new_stream);
                                            }
                                            Err(_) => {
                                                backend_kind.store(
                                                    AudioBackendKind::Null.to_u8(),
                                                    Ordering::Release,
                                                );
                                            }
                                        }
                                    }
                                    None => {
                                        // Desktop/headless stream cannot transfer consumer; leave unchanged.
                                        backend_kind.store(
                                            AudioBackendKind::Null.to_u8(),
                                            Ordering::Release,
                                        );
                                    }
                                }
                            }
                        }
                    }
                    EngineCommand::Play => {
                        focus_resume_pending = false;
                        shared.set_duck_gain(1.0);
                        pending_start_play = false;
                        shared.set_starting(false);
                        ensure_hardware_running(
                            &mut output_stream,
                            &shared,
                            &base_position_ms,
                            &mut resampler,
                            &mut eq,
                            &decoder,
                            &mut hardware_paused,
                            &mut paused_since,
                            &mut last_observed_frames,
                            &mut last_observed_cb_ticks,
                            None,
                            false,
                        );
                        stalled_since = None;
                        last_observed_frames = shared.played_frames();
                        last_observed_cb_ticks = shared.callback_ticks();
                        shared.set_playing(true);
                    }
                    EngineCommand::Pause => {
                        focus_resume_pending = false;
                        pending_start_play = false;
                        shared.set_starting(false);
                        stalled_since = None;
                        shared.set_playing(false);
                        paused_since = Some(Instant::now());
                    }
                    EngineCommand::Stop { pos_seq } => {
                        focus_resume_pending = false;
                        shared.set_duck_gain(1.0);
                        pending_start_play = false;
                        shared.set_starting(false);
                        stalled_since = None;
                        shared.set_playing(false);
                        paused_since = Some(Instant::now());
                        shared.mark_stale_up_to(total_written_samples);
                        shared.reset_played_frames(0);
                        base_position_ms.store(0, Ordering::Release);
                        applied_pos_seq.store(pos_seq, Ordering::Release);
                        decoder = None;
                        decoder_eof = false;
                        pending_drain_eof = None;
                        preloaded_next = None;
                        pending_out.clear();
                        pending_offset = 0;
                    }
                    EngineCommand::PreloadNext {
                        path,
                        next_generation_id,
                    } => {
                        queued_next_path = path.map(|p| (p, next_generation_id));
                        preloaded_next = None;
                    }
                    EngineCommand::LoadAndPlay {
                        path,
                        generation_id,
                        start_ms,
                        pos_seq,
                    } => {
                        shared.mark_stale_up_to(total_written_samples);
                        pending_out.clear();
                        pending_offset = 0;
                        preloaded_next = None;
                        decoder_eof = false;
                        pending_drain_eof = None;
                        stalled_since = None;
                        eq.reset_state();
                        active_gen = generation_id;

                        match open_decoder(&path, dsd_enabled) {
                            Ok(mut dec) => {
                                let actual_start = if start_ms > 0 {
                                    dec.seek_ms(start_ms).unwrap_or(0)
                                } else {
                                    0
                                };
                                let dec_spec = dec.output_spec();
                                let src_hz = dec.source_sample_rate_hz();
                                let dur = dec.duration_ms();
                                desired_output_sr =
                                    normalize_target_sample_rate(dec_spec.sample_rate_hz);

                                // Pause RT playback gate before reconfiguring the hardware sample
                                // rate so rate transitions are click-free and report the exact new
                                // negotiated rate in `TrackStarted` (D8 / SRC unlock).
                                focus_resume_pending = false;
                                shared.set_duck_gain(1.0);
                                shared.set_playing(false);
                                pending_start_play = true;
                                shared.set_starting(true);
                                ensure_hardware_running(
                                    &mut output_stream,
                                    &shared,
                                    &base_position_ms,
                                    &mut resampler,
                                    &mut eq,
                                    &None,
                                    &mut hardware_paused,
                                    &mut paused_since,
                                    &mut last_observed_frames,
                                    &mut last_observed_cb_ticks,
                                    Some(desired_output_sr),
                                    false,
                                );

                                let cur_out_sr = shared.output_sample_rate_hz();
                                resampler =
                                    StereoResampler::new(dec_spec.sample_rate_hz, cur_out_sr);
                                eq.set_sample_rate(cur_out_sr);
                                source_sr.store(src_hz, Ordering::Release);
                                duration_ms.store(dur, Ordering::Release);
                                base_position_ms.store(actual_start, Ordering::Release);
                                shared.reset_played_frames(0);
                                applied_pos_seq.store(pos_seq, Ordering::Release);
                                last_observed_frames = 0;
                                last_observed_cb_ticks = shared.callback_ticks();

                                decoder = Some(dec);
                                on_event(AudioEngineEvent::TrackStarted {
                                    generation_id,
                                    source_sample_rate_hz: src_hz,
                                    output_sample_rate_hz: cur_out_sr,
                                    duration_ms: dur,
                                });
                            }
                            Err(err) => {
                                pending_start_play = false;
                                shared.set_starting(false);
                                shared.set_playing(false);
                                decoder = None;
                                applied_pos_seq.store(pos_seq, Ordering::Release);
                                on_event(AudioEngineEvent::TrackError {
                                    generation_id,
                                    message: err.to_string(),
                                });
                            }
                        }
                    }
                    EngineCommand::Seek {
                        position_ms,
                        generation_id,
                        pos_seq,
                    } => {
                        let resume_after_seek = shared.is_playing() || pending_start_play;
                        active_gen = generation_id;
                        stalled_since = None;
                        shared.mark_stale_up_to(total_written_samples);
                        pending_out.clear();
                        pending_offset = 0;
                        resampler.reset();
                        eq.reset_state();

                        if let Some(dec) = decoder.as_mut() {
                            if let Ok(actual_ms) = dec.seek_ms(position_ms) {
                                decoder_eof = false;
                                pending_drain_eof = None;
                                base_position_ms.store(actual_ms, Ordering::Release);
                                shared.reset_played_frames(0);
                                last_observed_frames = 0;
                                last_observed_cb_ticks = shared.callback_ticks();
                            }
                        }
                        if resume_after_seek {
                            let need_reopen = output_stream
                                .as_ref()
                                .is_some_and(|s| s.is_disconnected());
                            if need_reopen {
                                ensure_hardware_running(
                                    &mut output_stream,
                                    &shared,
                                    &base_position_ms,
                                    &mut resampler,
                                    &mut eq,
                                    &decoder,
                                    &mut hardware_paused,
                                    &mut paused_since,
                                    &mut last_observed_frames,
                                    &mut last_observed_cb_ticks,
                                    None,
                                    false,
                                );
                            } else if let Some(stream) = output_stream.as_mut() {
                                let _ = stream.flush();
                            }
                            pending_start_play = false;
                            shared.set_starting(false);
                            hardware_paused = false;
                            paused_since = None;
                            shared.set_playing(true);
                            last_observed_frames = shared.played_frames();
                            last_observed_cb_ticks = shared.callback_ticks();
                        }
                        applied_pos_seq.store(pos_seq, Ordering::Release);
                    }
                }
            }
        };

        if !drain_cmds() {
            break;
        }

        // Periodic hardware stream lifecycle & self-healing stall watchdog.
        // CRITICAL: runs whenever `shared.is_playing() || pending_start_play` so a dead/preempted
        // AAudio/OpenSL stream after a phone call, short video, or voice message NEVER deadlocks
        // `pending_start_play` or freezes progress!
        if let Some(stream) = output_stream.as_ref() {
            let now = Instant::now();
            if shared.is_playing() || pending_start_play {
                if now.duration_since(last_watchdog_check) >= Duration::from_millis(200) {
                    last_watchdog_check = now;
                    let disconnected = stream.is_disconnected();
                    let cur_frames = shared.played_frames();
                    let cur_cb_ticks = shared.callback_ticks();
                    let ring_cap = producer.buffer().capacity();
                    let ring_has_audio = producer.slots() < ring_cap.saturating_sub(64);

                    let cb_advanced = cur_cb_ticks != last_observed_cb_ticks;
                    let frames_advanced = cur_frames != last_observed_frames;

                    let stalled = if cb_advanced
                        && (!shared.is_playing() || !ring_has_audio || frames_advanced)
                    {
                        last_observed_cb_ticks = cur_cb_ticks;
                        last_observed_frames = cur_frames;
                        stalled_since = None;
                        false
                    } else {
                        if cb_advanced {
                            last_observed_cb_ticks = cur_cb_ticks;
                        }
                        if frames_advanced {
                            last_observed_frames = cur_frames;
                        }
                        let start = *stalled_since.get_or_insert(now);
                        // 2000ms: HarmonyOS/Android music streams can legitimately be pulled on
                        // large offload chunks, so a shorter window would tear down a perfectly
                        // healthy renderer (which is exactly what caused periodic dropouts).
                        now.duration_since(start) >= Duration::from_millis(2000)
                    };

                    if disconnected || stalled {
                        let can_retry = last_recover_attempt
                            .is_none_or(|t| now.duration_since(t) >= Duration::from_millis(600));
                        if can_retry {
                            last_recover_attempt = Some(now);
                            stalled_since = None;
                            ensure_hardware_running(
                                &mut output_stream,
                                &shared,
                                &base_position_ms,
                                &mut resampler,
                                &mut eq,
                                &decoder,
                                &mut hardware_paused,
                                &mut paused_since,
                                &mut last_observed_frames,
                                &mut last_observed_cb_ticks,
                                None,
                                true,
                            );
                        }
                    }
                }
            } else if !hardware_paused {
                if let Some(since) = paused_since {
                    // Yield the hardware AAudio stream cleanly ~80ms after pause (well past 5ms micro-fade)
                    if now.duration_since(since) >= Duration::from_millis(80) {
                        if let Some(stream_mut) = output_stream.as_mut() {
                            let _ = stream_mut.pause();
                        }
                        hardware_paused = true;
                        paused_since = None;
                    }
                }
            }
        }

        // Flush any already-processed samples into the lock-free SPSC ring buffer first
        if pending_offset < pending_out.len() {
            let free = producer.slots() & !1;
            if free == 0 {
                thread::sleep(Duration::from_millis(2));
                continue;
            }
            let remaining = &pending_out[pending_offset..];
            let to_write = remaining.len().min(free) & !1;
            let mut wrote = 0usize;
            if to_write > 0 {
                if let Ok(mut chunk) = producer.write_chunk(to_write) {
                    let (s1, s2) = chunk.as_mut_slices();
                    s1.copy_from_slice(&remaining[..s1.len()]);
                    s2.copy_from_slice(&remaining[s1.len()..s1.len() + s2.len()]);
                    chunk.commit_all();
                    wrote = to_write;
                }
            }
            if wrote > 0 {
                pending_offset += wrote;
                total_written_samples += wrote as u64;
                if pending_start_play {
                    // Start only once the ring holds a healthy running start, otherwise an
                    // offload/low-power renderer immediately asks for more than we have and
                    // every gap turns into a silence burst (the "background stutter").
                    let buffered = producer
                        .buffer()
                        .capacity()
                        .saturating_sub(producer.slots());
                    let finishing = decoder_eof || decoder.is_none();
                    if buffered >= crate::ring::START_PREFILL_SAMPLES || finishing {
                        pending_start_play = false;
                        shared.set_starting(false);
                        ensure_hardware_running(
                            &mut output_stream,
                            &shared,
                            &base_position_ms,
                            &mut resampler,
                            &mut eq,
                            &decoder,
                            &mut hardware_paused,
                            &mut paused_since,
                            &mut last_observed_frames,
                            &mut last_observed_cb_ticks,
                            None,
                            false,
                        );
                        shared.set_playing(true);
                    }
                }
            }
            if pending_offset >= pending_out.len() {
                pending_out.clear();
                pending_offset = 0;
            }
            continue;
        }

        // Decode next chunk if we have an active, non-EOF decoder and room in the ring buffer
        if decoder_eof {
            if let Some(eof_gen) = pending_drain_eof {
                let ring_cap = producer.buffer().capacity();
                let drained =
                    producer.is_abandoned() || producer.slots() >= ring_cap.saturating_sub(2);
                if drained && (shared.is_playing() || pending_start_play || producer.is_abandoned())
                {
                    pending_start_play = false;
                    shared.set_starting(false);
                    pending_drain_eof = None;
                    on_event(AudioEngineEvent::TrackEnded {
                        generation_id: eof_gen,
                        gapless_transitioned: false,
                    });
                }
            }
            continue;
        }
        let Some(dec) = decoder.as_mut() else {
            continue;
        };

        // Gapless pre-open check when remaining duration < 3s (doc/04 §2.3)
        if preloaded_next.is_none() {
            let dur = dec.duration_ms();
            let pos = dec.position_ms();
            if dur > 0 && dur.saturating_sub(pos) <= GAPLESS_PRELOAD_THRESHOLD_MS {
                if let Some((next_path, next_gen)) = queued_next_path.take() {
                    if let Ok(next_dec) = open_decoder(&next_path, dsd_enabled) {
                        preloaded_next = Some(PreloadedTrack {
                            decoder: next_dec,
                            generation_id: next_gen,
                        });
                    }
                }
            }
        }

        if producer.slots() < 2048 {
            thread::sleep(Duration::from_millis(2));
            continue;
        }

        raw_pcm.clear();
        match dec.decode_next_stereo(&mut raw_pcm) {
            Ok(DecodeOutcome::Frames(_)) => {
                if !raw_pcm.is_empty() {
                    pending_out.clear();
                    pending_offset = 0;
                    resampler.process_interleaved(&raw_pcm, &mut pending_out);
                    eq.process_interleaved_stereo(&mut pending_out);
                }
            }
            Ok(DecodeOutcome::Eof) => {
                let ended_gen = active_gen;
                let can_gapless = preloaded_next.as_ref().is_some_and(|next| {
                    output_stream.is_none()
                        || normalize_target_sample_rate(next.decoder.output_spec().sample_rate_hz)
                            == desired_output_sr
                });
                if can_gapless {
                    let next = preloaded_next.take().unwrap();
                    // Seamless Gapless switch without flushing ring buffer or introducing silence!
                    let dec_spec = next.decoder.output_spec();
                    let src_hz = next.decoder.source_sample_rate_hz();
                    let dur = next.decoder.duration_ms();
                    let cur_out_sr = shared.output_sample_rate_hz();

                    resampler = StereoResampler::new(dec_spec.sample_rate_hz, cur_out_sr);
                    source_sr.store(src_hz, Ordering::Release);
                    duration_ms.store(dur, Ordering::Release);
                    base_position_ms.store(0, Ordering::Release);
                    shared.reset_played_frames(0);
                    last_observed_frames = 0;
                    active_gen = next.generation_id;
                    decoder = Some(next.decoder);
                    decoder_eof = false;

                    on_event(AudioEngineEvent::TrackEnded {
                        generation_id: ended_gen,
                        gapless_transitioned: true,
                    });
                    on_event(AudioEngineEvent::TrackStarted {
                        generation_id: active_gen,
                        source_sample_rate_hz: src_hz,
                        output_sample_rate_hz: cur_out_sr,
                        duration_ms: dur,
                    });
                } else {
                    // Either no next track or next track has a different native sample rate:
                    // drain Track A completely so Track B reconfigures the Hi-Fi DAC without SRC!
                    preloaded_next = None;
                    decoder_eof = true;
                    pending_drain_eof = Some(ended_gen);
                }
            }
            Err(err) => {
                decoder = None;
                decoder_eof = false;
                pending_drain_eof = None;
                shared.set_playing(false);
                on_event(AudioEngineEvent::TrackError {
                    generation_id: active_gen,
                    message: err.to_string(),
                });
            }
        }
    }
}
