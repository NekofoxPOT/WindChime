//! Lock-free three-stage audio engine, Symphonia + native DSD streaming decoders,
//! `rtrb` SPSC ring bridge, and platform output sinks (AAudio / cpal / Null)
//! for WindChime (铃音) (doc/04, doc/08 G1).

pub mod decoder;
pub mod engine;
pub mod ring;
pub mod sink;

use std::sync::atomic::{AtomicU64, Ordering};

pub use decoder::{
    open_decoder, AudioDecodeError, AudioDecoder, DecodeOutcome, DffStreamDecoder,
    DsfStreamDecoder, SymphoniaDecoder,
};
pub use engine::{
    resolve_src_target_rate, AudioBufferPreset, AudioEngine, AudioEngineEvent, AudioEngineSnapshot,
    AudioSrcMode, GAPLESS_PRELOAD_THRESHOLD_MS,
};
pub use ring::{
    create_realtime_channel, RealtimeConsumer, RealtimeSharedState, DEFAULT_RING_SAMPLES,
};
pub use sink::{
    candidate_output_sample_rates, default_android_backend, is_aaudio_supported_on_device,
    normalize_target_sample_rate, open_platform_stream, AudioBackendKind, AudioSink,
    AudioSinkError, NullAudioSink, RealtimeOutputStream,
};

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

    /// Advances the counter to at least `min_gen` without ever moving backwards,
    /// returning the resulting generation value.
    pub fn ensure_at_least(&self, min_gen: u64) -> u64 {
        self.inner.fetch_max(min_gen, Ordering::AcqRel).max(min_gen)
    }
}

#[cfg(test)]
mod tests {
    use std::f32::consts::PI;
    use std::path::{Path, PathBuf};
    use std::sync::mpsc;
    use std::time::{Duration, Instant};

    use windchime_dsp::AudioSpec;

    use super::*;

    fn write_sine_wav(path: &Path, sample_rate: u32, duration_ms: u32, freq_hz: f32) {
        let channels: u16 = 2;
        let bits: u16 = 16;
        let frames = (sample_rate as u64 * u64::from(duration_ms) / 1_000) as usize;
        let byte_rate = sample_rate * u32::from(channels) * u32::from(bits / 8);
        let block_align = channels * (bits / 8);
        let data_size = (frames * 4) as u32;

        let mut buf = Vec::with_capacity(44 + data_size as usize);
        buf.extend_from_slice(b"RIFF");
        buf.extend_from_slice(&(36 + data_size).to_le_bytes());
        buf.extend_from_slice(b"WAVEfmt ");
        buf.extend_from_slice(&16u32.to_le_bytes());
        buf.extend_from_slice(&1u16.to_le_bytes());
        buf.extend_from_slice(&channels.to_le_bytes());
        buf.extend_from_slice(&sample_rate.to_le_bytes());
        buf.extend_from_slice(&byte_rate.to_le_bytes());
        buf.extend_from_slice(&block_align.to_le_bytes());
        buf.extend_from_slice(&bits.to_le_bytes());
        buf.extend_from_slice(b"data");
        buf.extend_from_slice(&data_size.to_le_bytes());

        for i in 0..frames {
            let s = (2.0 * PI * freq_hz * (i as f32) / (sample_rate as f32)).sin() * 0.5;
            let sample_i16 = (s * 32767.0) as i16;
            buf.extend_from_slice(&sample_i16.to_le_bytes());
            buf.extend_from_slice(&sample_i16.to_le_bytes());
        }
        std::fs::write(path, buf).unwrap();
    }

    fn write_test_dsf(path: &Path, block_count: usize) {
        let block_size = 4096usize;
        let channels = 2usize;
        let payload_len = (block_count * block_size * channels) as u64;
        let data_chunk_size = 12 + payload_len;
        let total_size = 28 + 52 + data_chunk_size;
        let sample_count = (block_count * block_size * 8) as u64;

        let mut buf = Vec::with_capacity(total_size as usize);
        buf.extend_from_slice(b"DSD ");
        buf.extend_from_slice(&28u64.to_le_bytes());
        buf.extend_from_slice(&total_size.to_le_bytes());
        buf.extend_from_slice(&0u64.to_le_bytes());
        buf.extend_from_slice(b"fmt ");
        buf.extend_from_slice(&52u64.to_le_bytes());
        buf.extend_from_slice(&1u32.to_le_bytes());
        buf.extend_from_slice(&0u32.to_le_bytes());
        buf.extend_from_slice(&2u32.to_le_bytes());
        buf.extend_from_slice(&2u32.to_le_bytes());
        buf.extend_from_slice(&2_822_400u32.to_le_bytes());
        buf.extend_from_slice(&1u32.to_le_bytes());
        buf.extend_from_slice(&sample_count.to_le_bytes());
        buf.extend_from_slice(&(block_size as u32).to_le_bytes());
        buf.extend_from_slice(&0u32.to_le_bytes());
        buf.extend_from_slice(b"data");
        buf.extend_from_slice(&data_chunk_size.to_le_bytes());
        buf.resize(total_size as usize, 0x69);
        std::fs::write(path, buf).unwrap();
    }

    fn temp_audio_dir(label: &str) -> PathBuf {
        let dir =
            std::env::temp_dir().join(format!("windchime_audio_{label}_{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        dir
    }

    #[test]
    fn generation_counter_increments_monotonically() {
        let gen = GenerationCounter::new(0);
        assert_eq!(gen.current(), 0);
        assert_eq!(gen.bump(), 1);
        assert_eq!(gen.bump(), 2);
        assert_eq!(gen.current(), 2);
        assert_eq!(gen.ensure_at_least(1), 2);
        assert_eq!(gen.ensure_at_least(5), 5);
        assert_eq!(gen.current(), 5);
    }

    #[test]
    fn candidate_sample_rates_preserve_clock_families_without_forced_src() {
        assert_eq!(normalize_target_sample_rate(44_100), 44_100);
        assert_eq!(normalize_target_sample_rate(88_200), 88_200);
        assert_eq!(normalize_target_sample_rate(96_000), 96_000);
        assert_eq!(normalize_target_sample_rate(176_400), 176_400);
        assert_eq!(normalize_target_sample_rate(192_000), 192_000);
        assert_eq!(normalize_target_sample_rate(22_050), 44_100);
        assert_eq!(normalize_target_sample_rate(32_000), 48_000);

        assert_eq!(candidate_output_sample_rates(44_100), vec![44_100, 48_000]);
        assert_eq!(candidate_output_sample_rates(48_000), vec![48_000]);
        assert_eq!(
            candidate_output_sample_rates(88_200),
            vec![88_200, 44_100, 48_000]
        );
        assert_eq!(candidate_output_sample_rates(96_000), vec![96_000, 48_000]);
        assert_eq!(
            candidate_output_sample_rates(176_400),
            vec![176_400, 88_200, 44_100, 48_000]
        );
        assert_eq!(
            candidate_output_sample_rates(192_000),
            vec![192_000, 96_000, 48_000]
        );
        assert_eq!(
            candidate_output_sample_rates(352_800),
            vec![352_800, 176_400, 88_200, 44_100, 48_000]
        );
        assert_eq!(
            candidate_output_sample_rates(384_000),
            vec![384_000, 192_000, 96_000, 48_000]
        );
        assert_eq!(
            resolve_src_target_rate(AudioSrcMode::Disabled, 88_200),
            88_200
        );
        assert_eq!(
            resolve_src_target_rate(AudioSrcMode::Fixed44k1, 96_000),
            44_100
        );
        assert_eq!(
            resolve_src_target_rate(AudioSrcMode::Fixed48k, 96_000),
            48_000
        );
        assert_eq!(
            resolve_src_target_rate(AudioSrcMode::Fixed96k, 44_100),
            96_000
        );
        assert_eq!(
            resolve_src_target_rate(AudioSrcMode::Fixed192k, 44_100),
            192_000
        );
        assert_eq!(
            AudioBufferPreset::Custom.prefill_samples_for(48_000, 100),
            9_600
        );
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

    #[test]
    fn g1_hundred_random_seeks_and_gapless_transition_have_zero_xruns() {
        let dir = temp_audio_dir("g1_pipeline");
        let track_a = dir.join("track_a.wav");
        let track_b = dir.join("track_b.wav");
        write_sine_wav(&track_a, 44_100, 400, 440.0);
        write_sine_wav(&track_b, 44_100, 400, 880.0);

        let (ev_tx, ev_rx) = mpsc::channel();
        let (engine, mut consumer) = AudioEngine::spawn_headless(44_100, move |ev| {
            let _ = ev_tx.send(ev);
        });

        engine.load_and_play(&track_a, 1, 0);
        let started = ev_rx
            .recv_timeout(Duration::from_secs(2))
            .expect("TrackStarted");
        assert!(matches!(
            started,
            AudioEngineEvent::TrackStarted {
                generation_id: 1,
                ..
            }
        ));

        // G1 Exit Criterion ②: 100 rapid pseudo-random seeks with zero panics / buffer leaks
        let mut lcg: u64 = 0x1234_5678_9ABC_DEF0;
        let mut block = [0.0_f32; 512];
        for i in 0..100u64 {
            lcg = lcg.wrapping_mul(6364136223846793005).wrapping_add(1);
            let target_ms = lcg % 350;
            engine.seek(target_ms, 10 + i);
            if i % 10 == 0 {
                std::thread::sleep(Duration::from_millis(2));
                consumer.fill_stereo_output(&mut block);
            }
        }

        // Now seek back to 0, preload Track B (<3s triggers gapless), and pull across boundary!
        engine.preload_next(Some(track_b.clone()), 200);
        engine.seek(0, 150);
        // Allow decode thread to prefill ring buffer before real-time pulls begin
        std::thread::sleep(Duration::from_millis(25));

        let mut saw_gapless = false;
        let deadline = Instant::now() + Duration::from_secs(3);
        let mut non_zero_samples = 0usize;
        while Instant::now() < deadline && !saw_gapless {
            consumer.fill_stereo_output(&mut block);
            non_zero_samples += block.iter().filter(|&&s| s.abs() > 1e-4).count();
            while let Ok(ev) = ev_rx.try_recv() {
                if matches!(
                    ev,
                    AudioEngineEvent::TrackEnded {
                        gapless_transitioned: true,
                        ..
                    }
                ) {
                    saw_gapless = true;
                }
            }
            std::thread::sleep(Duration::from_millis(1));
        }

        // Pull additional blocks across Track A + gapless Track B from the ring buffer
        for _ in 0..40 {
            consumer.fill_stereo_output(&mut block);
            non_zero_samples += block.iter().filter(|&&s| s.abs() > 1e-4).count();
        }

        assert!(
            saw_gapless,
            "expected gapless transition from track_a to track_b"
        );
        assert!(
            non_zero_samples > 10_000,
            "expected continuous non-silent PCM frames, got {non_zero_samples}"
        );
        assert_eq!(
            engine.snapshot().xrun_count,
            0,
            "expected zero xruns during gapless playback"
        );

        drop(engine);
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn g5_dsf_streaming_demodulator_decodes_and_seeks_with_zero_temp_files() {
        let dir = temp_audio_dir("dsf_stream");
        let dsf_path = dir.join("test_dsd64.dsf");
        write_test_dsf(&dsf_path, 4);

        // Disabled DSD must return explicit error without panic (G5 exit criterion ④)
        assert!(matches!(
            open_decoder(&dsf_path, false),
            Err(AudioDecodeError::DsdDisabled)
        ));

        let mut dec = open_decoder(&dsf_path, true).expect("DSF stream should open");
        assert_eq!(dec.source_sample_rate_hz(), 2_822_400);
        assert_eq!(dec.output_spec().sample_rate_hz, 88_200);

        let mut out = Vec::new();
        let outcome = dec
            .decode_next_stereo(&mut out)
            .expect("decode first block");
        assert_eq!(outcome, DecodeOutcome::Frames(1024));
        assert!(out.iter().all(|s| s.is_finite() && s.abs() <= 1.0));

        // Seek back to 0 cleanly
        assert_eq!(dec.seek_ms(0).unwrap(), 0);

        // Verify zero temp WAV files created in directory
        let files: Vec<_> = std::fs::read_dir(&dir).unwrap().collect();
        assert_eq!(
            files.len(),
            1,
            "DSD streaming must create 0 temporary files"
        );

        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn dynamic_sample_rate_reconfigure_and_watchdog_recovery() {
        use std::sync::atomic::{AtomicBool, AtomicU32, AtomicUsize, Ordering};
        use std::sync::Arc;

        struct MockHiFiStream {
            consumer: Arc<std::sync::Mutex<Option<RealtimeConsumer>>>,
            stop_flag: Arc<AtomicBool>,
            stalled: Arc<AtomicBool>,
            requested_sr: u32,
            actual_sr: Arc<AtomicU32>,
            recover_count: Arc<AtomicUsize>,
            reconfig_log: Arc<std::sync::Mutex<Vec<u32>>>,
            pump: Option<std::thread::JoinHandle<()>>,
        }

        impl MockHiFiStream {
            fn start_pump(&mut self) {
                if self.pump.is_some() {
                    return;
                }
                let stop = Arc::clone(&self.stop_flag);
                let stalled = Arc::clone(&self.stalled);
                let cons = Arc::clone(&self.consumer);
                self.pump = Some(std::thread::spawn(move || {
                    let mut buf = [0.0_f32; 512];
                    while !stop.load(Ordering::Acquire) {
                        if !stalled.load(Ordering::Acquire) {
                            if let Ok(mut guard) = cons.lock() {
                                if let Some(c) = guard.as_mut() {
                                    c.fill_stereo_output(&mut buf);
                                }
                            }
                        }
                        std::thread::sleep(Duration::from_millis(2));
                    }
                }));
            }
        }

        impl Drop for MockHiFiStream {
            fn drop(&mut self) {
                self.stop_flag.store(true, Ordering::Release);
                if let Some(h) = self.pump.take() {
                    let _ = h.join();
                }
            }
        }

        impl RealtimeOutputStream for MockHiFiStream {
            fn backend_kind(&self) -> AudioBackendKind {
                AudioBackendKind::AAudio
            }
            fn actual_sample_rate_hz(&self) -> u32 {
                self.actual_sr.load(Ordering::Acquire)
            }
            fn requested_sample_rate_hz(&self) -> u32 {
                self.requested_sr
            }
            fn start(&mut self) -> Result<(), AudioSinkError> {
                self.start_pump();
                Ok(())
            }
            fn pause(&mut self) -> Result<(), AudioSinkError> {
                Ok(())
            }
            fn stop(&mut self) -> Result<(), AudioSinkError> {
                Ok(())
            }
            fn ensure_running(&mut self) -> Result<u32, AudioSinkError> {
                self.start_pump();
                Ok(self.actual_sample_rate_hz())
            }
            fn reconfigure_sample_rate(
                &mut self,
                requested_hz: u32,
            ) -> Result<u32, AudioSinkError> {
                let norm = normalize_target_sample_rate(requested_hz);
                self.requested_sr = norm;
                self.actual_sr.store(norm, Ordering::Release);
                self.reconfig_log.lock().unwrap().push(norm);
                self.start_pump();
                Ok(norm)
            }
            fn recover_stream(&mut self) -> Result<u32, AudioSinkError> {
                self.recover_count.fetch_add(1, Ordering::AcqRel);
                // Recovering un-stalls the simulated zombie stream and flushes stale samples
                if let Ok(mut guard) = self.consumer.lock() {
                    if let Some(c) = guard.as_mut() {
                        c.discard_stale_now();
                    }
                }
                self.stalled.store(false, Ordering::Release);
                self.start_pump();
                Ok(self.actual_sample_rate_hz())
            }
        }

        let dir = temp_audio_dir("hifi_reconfig_watchdog");
        let wav_44k = dir.join("track_44k.wav");
        let wav_96k = dir.join("track_96k.wav");
        let dsf_88k = dir.join("track_dsd64.dsf");
        write_sine_wav(&wav_44k, 44_100, 600, 440.0);
        write_sine_wav(&wav_96k, 96_000, 600, 880.0);
        write_test_dsf(&dsf_88k, 8);

        let stalled = Arc::new(AtomicBool::new(false));
        let recover_count = Arc::new(AtomicUsize::new(0));
        let reconfig_log = Arc::new(std::sync::Mutex::new(Vec::new()));

        let s_clone = Arc::clone(&stalled);
        let r_clone = Arc::clone(&recover_count);
        let l_clone = Arc::clone(&reconfig_log);
        let (ev_tx, ev_rx) = mpsc::channel();
        let engine = AudioEngine::spawn_with_stream_for_test(
            48_000,
            move |consumer| {
                Box::new(MockHiFiStream {
                    consumer: Arc::new(std::sync::Mutex::new(Some(consumer))),
                    stop_flag: Arc::new(AtomicBool::new(false)),
                    stalled: s_clone,
                    requested_sr: 48_000,
                    actual_sr: Arc::new(AtomicU32::new(48_000)),
                    recover_count: r_clone,
                    reconfig_log: l_clone,
                    pump: None,
                })
            },
            move |ev| {
                let _ = ev_tx.send(ev);
            },
        );

        // 1. Play 44.1 kHz -> output switches directly to 44,100 Hz (zero SRC!)
        engine.load_and_play(&wav_44k, 1, 0);
        let ev1 = ev_rx.recv_timeout(Duration::from_secs(2)).unwrap();
        assert!(matches!(
            ev1,
            AudioEngineEvent::TrackStarted {
                generation_id: 1,
                source_sample_rate_hz: 44_100,
                output_sample_rate_hz: 44_100,
                ..
            }
        ));

        // 2. Switch to 96 kHz -> output switches directly to 96,000 Hz (zero SRC!)
        engine.load_and_play(&wav_96k, 2, 0);
        let ev2 = ev_rx.recv_timeout(Duration::from_secs(2)).unwrap();
        assert!(matches!(
            ev2,
            AudioEngineEvent::TrackStarted {
                generation_id: 2,
                source_sample_rate_hz: 96_000,
                output_sample_rate_hz: 96_000,
                ..
            }
        ));

        // 3. Switch to DSD64 (.dsf) -> demodulated at 88.2 kHz, output switches to 88,200 Hz!
        engine.load_and_play(&dsf_88k, 3, 0);
        let ev3 = ev_rx.recv_timeout(Duration::from_secs(2)).unwrap();
        assert!(matches!(
            ev3,
            AudioEngineEvent::TrackStarted {
                generation_id: 3,
                source_sample_rate_hz: 2_822_400,
                output_sample_rate_hz: 88_200,
                ..
            }
        ));
        assert_eq!(*reconfig_log.lock().unwrap(), vec![44_100, 96_000, 88_200]);

        // 4. Simulate a post-call / short-video zombie stream stall DURING LoadAndPlay (`pending_start_play`)!
        stalled.store(true, Ordering::Release);
        engine.load_and_play(&wav_44k, 4, 0);
        let deadline = Instant::now() + Duration::from_secs(3);
        while Instant::now() < deadline {
            if recover_count.load(Ordering::Acquire) > 0 && engine.snapshot().position_ms > 0 {
                break;
            }
            std::thread::sleep(Duration::from_millis(25));
        }
        assert!(
            recover_count.load(Ordering::Acquire) >= 1,
            "watchdog MUST recover stalled stream even during pending_start_play"
        );
        assert!(
            engine.snapshot().position_ms > 0,
            "progress MUST advance after watchdog recovers stalled stream"
        );

        drop(engine);
        let _ = std::fs::remove_dir_all(&dir);
    }
}
