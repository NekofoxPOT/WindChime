//! Three-stage lock-free WindChime audio playback engine (doc/04 §2.2, G1).
//!
//! Architecture:
//! `[Control API] --mpsc--> [Decode + Resample + 10-Band EQ Thread] --rtrb SPSC--> [RT Callback]`
//!
//! - Seek bumps `generation_id`, flushes ring buffer & resets resampler/EQ delay lines.
//! - Gapless preloads the queued next track when remaining duration drops below `< 3s`.
//! - Supports both live platform streams (AAudio / cpal) and headless pull consumers for tests.

use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU32, AtomicU64, Ordering};
use std::sync::mpsc::{self, Receiver, Sender};
use std::sync::{Arc, Mutex};
use std::thread::{self, JoinHandle};
use std::time::Duration;

use rtrb::Producer;
use windchime_dsp::{EqBand, FilterKind, StereoResampler, TenBandEqChain};

use crate::decoder::{open_decoder, AudioDecoder, DecodeOutcome};
use crate::ring::{
    create_realtime_channel, RealtimeConsumer, RealtimeSharedState, DEFAULT_RING_SAMPLES,
};
use crate::sink::{open_platform_stream, AudioBackendKind, RealtimeOutputStream};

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
    },
    PreloadNext {
        path: Option<PathBuf>,
        next_generation_id: u64,
    },
    Play,
    Pause,
    Stop,
    Seek {
        position_ms: u64,
        generation_id: u64,
    },
    SetVolume(f32),
    SetDsdEnabled(bool),
    SetEqEnabled(bool),
    SetEqBand {
        index: usize,
        kind: FilterKind,
        band: EqBand,
    },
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
}

/// Lock-free WindChime audio engine handle (`Send + Sync`).
pub struct AudioEngine {
    cmd_tx: Mutex<Sender<EngineCommand>>,
    shared: Arc<RealtimeSharedState>,
    source_sr: Arc<AtomicU32>,
    duration_ms: Arc<AtomicU64>,
    base_position_ms: Arc<AtomicU64>,
    backend_kind: AudioBackendKind,
    worker: Mutex<Option<JoinHandle<()>>>,
}

impl AudioEngine {
    /// Spawns a live platform audio engine (AAudio on Android, `cpal` on desktop).
    /// Falls back cleanly to headless mode if no audio output device exists (e.g. CI).
    pub fn spawn_platform<F>(on_event: F) -> Self
    where
        F: Fn(AudioEngineEvent) + Send + 'static,
    {
        let (producer, consumer, shared) = create_realtime_channel(DEFAULT_RING_SAMPLES, 48_000);
        let (backend_kind, output_stream, actual_sr) = match open_platform_stream(48_000, consumer)
        {
            Ok(mut stream) => {
                let kind = stream.backend_kind();
                let sr = stream.actual_sample_rate_hz();
                let _ = stream.start();
                (kind, Some(stream), sr)
            }
            Err(_) => (AudioBackendKind::Null, None, 48_000),
        };
        shared.set_output_sample_rate_hz(actual_sr);
        Self::spawn_with_producer(producer, shared, backend_kind, output_stream, on_event)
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

        let worker_shared = Arc::clone(&shared);
        let worker_source_sr = Arc::clone(&source_sr);
        let worker_duration = Arc::clone(&duration_ms);
        let worker_base_pos = Arc::clone(&base_position_ms);

        let worker = thread::Builder::new()
            .name("windchime-decode".to_string())
            .spawn(move || {
                // Keep hardware stream alive for the exact lifetime of the decode thread
                let _keep_stream_alive = output_stream;
                run_decode_loop(
                    cmd_rx,
                    producer,
                    worker_shared,
                    worker_source_sr,
                    worker_duration,
                    worker_base_pos,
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
            backend_kind,
            worker: Mutex::new(Some(worker)),
        }
    }

    fn send_cmd(&self, cmd: EngineCommand) {
        if let Ok(tx) = self.cmd_tx.lock() {
            let _ = tx.send(cmd);
        }
    }

    pub fn load_and_play(&self, path: &Path, generation_id: u64, start_ms: u64) {
        self.send_cmd(EngineCommand::LoadAndPlay {
            path: path.to_path_buf(),
            generation_id,
            start_ms,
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
        self.send_cmd(EngineCommand::Stop);
    }

    pub fn seek(&self, position_ms: u64, generation_id: u64) {
        self.send_cmd(EngineCommand::Seek {
            position_ms,
            generation_id,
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

    /// Lock-free telemetry snapshot (safe to call from any thread at 5Hz+).
    pub fn snapshot(&self) -> AudioEngineSnapshot {
        let out_sr = self.shared.output_sample_rate_hz();
        let played_ms = self
            .shared
            .played_frames()
            .saturating_mul(1_000)
            .checked_div(u64::from(out_sr))
            .unwrap_or(0);
        let dur = self.duration_ms.load(Ordering::Acquire);
        let pos = self
            .base_position_ms
            .load(Ordering::Acquire)
            .saturating_add(played_ms);
        let clamped_pos = if dur > 0 { pos.min(dur) } else { pos };

        AudioEngineSnapshot {
            backend: self.backend_kind,
            is_playing: self.shared.is_playing(),
            source_sample_rate_hz: self.source_sr.load(Ordering::Acquire),
            output_sample_rate_hz: out_sr,
            position_ms: clamped_pos,
            duration_ms: dur,
            xrun_count: self.shared.xrun_count(),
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

fn run_decode_loop<F>(
    cmd_rx: Receiver<EngineCommand>,
    mut producer: Producer<f32>,
    shared: Arc<RealtimeSharedState>,
    source_sr: Arc<AtomicU32>,
    duration_ms: Arc<AtomicU64>,
    base_position_ms: Arc<AtomicU64>,
    on_event: F,
) where
    F: Fn(AudioEngineEvent),
{
    let out_sr = shared.output_sample_rate_hz();
    let mut dsd_enabled = true;
    let mut eq = TenBandEqChain::new_flat(out_sr);
    let mut decoder: Option<Box<dyn AudioDecoder>> = None;
    let mut decoder_eof = false;
    let mut pending_start_play = false;
    let mut resampler = StereoResampler::new(out_sr, out_sr);
    let mut active_gen: u64 = 0;

    let mut queued_next_path: Option<(PathBuf, u64)> = None;
    let mut preloaded_next: Option<PreloadedTrack> = None;

    let mut raw_pcm: Vec<f32> = Vec::with_capacity(8_192);
    let mut pending_out: Vec<f32> = Vec::with_capacity(16_384);
    let mut pending_offset: usize = 0;

    let mut total_written_samples: u64 = 0;

    loop {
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
                    EngineCommand::Play => {
                        pending_start_play = false;
                        shared.set_playing(true);
                    }
                    EngineCommand::Pause => {
                        pending_start_play = false;
                        shared.set_playing(false);
                    }
                    EngineCommand::Stop => {
                        pending_start_play = false;
                        shared.set_playing(false);
                        shared.mark_stale_up_to(total_written_samples);
                        shared.reset_played_frames(0);
                        base_position_ms.store(0, Ordering::Release);
                        decoder = None;
                        decoder_eof = false;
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
                    } => {
                        shared.mark_stale_up_to(total_written_samples);
                        pending_out.clear();
                        pending_offset = 0;
                        preloaded_next = None;
                        decoder_eof = false;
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
                                let cur_out_sr = shared.output_sample_rate_hz();

                                resampler =
                                    StereoResampler::new(dec_spec.sample_rate_hz, cur_out_sr);
                                eq.set_sample_rate(cur_out_sr);
                                source_sr.store(src_hz, Ordering::Release);
                                duration_ms.store(dur, Ordering::Release);
                                base_position_ms.store(actual_start, Ordering::Release);
                                shared.reset_played_frames(0);
                                // Wait for the first decoded PCM block to enter `rtrb` before
                                // opening the RT gate so AAudio never sees startup xruns.
                                shared.set_playing(false);
                                pending_start_play = true;

                                decoder = Some(dec);
                                on_event(AudioEngineEvent::TrackStarted {
                                    generation_id,
                                    source_sample_rate_hz: src_hz,
                                    output_sample_rate_hz: cur_out_sr,
                                    duration_ms: dur,
                                });
                            }
                            Err(err) => {
                                shared.set_playing(false);
                                decoder = None;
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
                    } => {
                        let resume_after_seek = shared.is_playing() || pending_start_play;
                        if resume_after_seek {
                            shared.set_playing(false);
                            pending_start_play = true;
                        }
                        active_gen = generation_id;
                        shared.mark_stale_up_to(total_written_samples);
                        pending_out.clear();
                        pending_offset = 0;
                        resampler.reset();
                        eq.reset_state();

                        if let Some(dec) = decoder.as_mut() {
                            if let Ok(actual_ms) = dec.seek_ms(position_ms) {
                                decoder_eof = false;
                                base_position_ms.store(actual_ms, Ordering::Release);
                                shared.reset_played_frames(0);
                            }
                        }
                    }
                }
            }
        };

        if !drain_cmds() {
            break;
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
            if to_write > 0 {
                if let Ok(mut chunk) = producer.write_chunk(to_write) {
                    let (s1, s2) = chunk.as_mut_slices();
                    s1.copy_from_slice(&remaining[..s1.len()]);
                    s2.copy_from_slice(&remaining[s1.len()..s1.len() + s2.len()]);
                    chunk.commit_all();
                    pending_offset += to_write;
                    total_written_samples += to_write as u64;
                    if pending_start_play {
                        pending_start_play = false;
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
                if let Some(next) = preloaded_next.take() {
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
                    decoder_eof = true;
                    on_event(AudioEngineEvent::TrackEnded {
                        generation_id: ended_gen,
                        gapless_transitioned: false,
                    });
                }
            }
            Err(err) => {
                decoder = None;
                decoder_eof = false;
                shared.set_playing(false);
                on_event(AudioEngineEvent::TrackError {
                    generation_id: active_gen,
                    message: err.to_string(),
                });
            }
        }
    }
}
