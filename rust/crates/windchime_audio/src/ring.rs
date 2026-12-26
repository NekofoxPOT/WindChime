//! Hard-real-time lock-free SPSC ring buffer bridge (`rtrb`) between the decode thread
//! and the hardware audio callback thread (doc/04 §2.3).
//!
//! IRON RULE: [`RealtimeConsumer::fill_stereo_output`] MUST NEVER lock a mutex, allocate on
//! the heap, perform I/O, log, or call across FFI.

use std::sync::atomic::{AtomicBool, AtomicU32, AtomicU64, Ordering};
use std::sync::Arc;

use rtrb::{Consumer, Producer, RingBuffer};
use windchime_dsp::MicroFade;

/// Default ring buffer capacity (1.0 s of interleaved stereo f32 @ 48 kHz = 96,000 samples).
///
/// Gives a generous cushion against background scheduler jitter and OS burst reads without
/// adding excessive seek/memory latency.
pub const DEFAULT_RING_SAMPLES: usize = 96_000;

/// Samples that must be buffered before the renderer is (re)started (~170 ms stereo @ 48 kHz),
/// preventing underruns on the very first hardware callback while keeping cold start snappy.
pub const START_PREFILL_SAMPLES: usize = 16_384;

/// Atomic-only shared control block bridging control/decode threads and the RT callback.
#[derive(Debug)]
pub struct RealtimeSharedState {
    playing: AtomicBool,
    starting: AtomicBool,
    volume_bits: AtomicU32,
    duck_gain_bits: AtomicU32,
    played_frames: AtomicU64,
    callback_ticks: AtomicU64,
    xrun_count: AtomicU64,
    /// Monotonic sample index below which all ring-buffer samples are stale (pre-seek/pre-switch).
    /// Idempotent across arbitrarily many rapid seeks: never drops post-seek samples!
    stale_cutoff_samples: AtomicU64,
    output_sample_rate_hz: AtomicU32,
}

impl RealtimeSharedState {
    pub fn new(initial_sample_rate_hz: u32) -> Self {
        Self {
            playing: AtomicBool::new(false),
            starting: AtomicBool::new(false),
            volume_bits: AtomicU32::new(1.0_f32.to_bits()),
            duck_gain_bits: AtomicU32::new(1.0_f32.to_bits()),
            played_frames: AtomicU64::new(0),
            callback_ticks: AtomicU64::new(0),
            xrun_count: AtomicU64::new(0),
            stale_cutoff_samples: AtomicU64::new(0),
            output_sample_rate_hz: AtomicU32::new(initial_sample_rate_hz.max(8_000)),
        }
    }

    pub fn set_playing(&self, playing: bool) {
        self.playing.store(playing, Ordering::Release);
    }

    pub fn is_playing(&self) -> bool {
        self.playing.load(Ordering::Acquire)
    }

    pub fn set_starting(&self, starting: bool) {
        self.starting.store(starting, Ordering::Release);
    }

    pub fn is_starting(&self) -> bool {
        self.starting.load(Ordering::Acquire)
    }

    pub fn set_volume(&self, volume: f32) {
        let clamped = if volume.is_finite() {
            volume.clamp(0.0, 1.0)
        } else {
            1.0
        };
        self.volume_bits.store(clamped.to_bits(), Ordering::Release);
    }

    pub fn volume(&self) -> f32 {
        f32::from_bits(self.volume_bits.load(Ordering::Acquire))
    }

    /// Sets temporary audio-focus ducking multiplier (`0.0..=1.0`) without overwriting user volume.
    pub fn set_duck_gain(&self, gain: f32) {
        let clamped = if gain.is_finite() {
            gain.clamp(0.0, 1.0)
        } else {
            1.0
        };
        self.duck_gain_bits
            .store(clamped.to_bits(), Ordering::Release);
    }

    pub fn duck_gain(&self) -> f32 {
        f32::from_bits(self.duck_gain_bits.load(Ordering::Acquire))
    }

    /// Marks every sample written strictly before `total_written_samples` as stale.
    /// Idempotent across bursts of rapid seeks; guarantees newly written post-seek samples survive.
    pub fn mark_stale_up_to(&self, total_written_samples: u64) {
        self.stale_cutoff_samples
            .store(total_written_samples, Ordering::Release);
    }

    pub fn played_frames(&self) -> u64 {
        self.played_frames.load(Ordering::Acquire)
    }

    pub fn reset_played_frames(&self, frames: u64) {
        self.played_frames.store(frames, Ordering::Release);
    }

    /// Monotonic heartbeat incremented on every RT audio callback invocation,
    /// allowing the decode-thread watchdog to detect zombie/stalled hardware streams
    /// even when `playing == false` (`pending_start_play`) or during EOF drain.
    pub fn callback_ticks(&self) -> u64 {
        self.callback_ticks.load(Ordering::Acquire)
    }

    pub fn xrun_count(&self) -> u64 {
        self.xrun_count.load(Ordering::Acquire)
    }

    pub fn set_output_sample_rate_hz(&self, sr: u32) {
        self.output_sample_rate_hz
            .store(sr.max(8_000), Ordering::Release);
    }

    pub fn output_sample_rate_hz(&self) -> u32 {
        self.output_sample_rate_hz.load(Ordering::Acquire)
    }
}

/// Real-time consumer owned exclusively by the hardware audio callback thread.
pub struct RealtimeConsumer {
    consumer: Consumer<f32>,
    shared: Arc<RealtimeSharedState>,
    fade: MicroFade,
    last_sr: u32,
    consumed_samples: u64,
}

impl RealtimeConsumer {
    pub fn new(consumer: Consumer<f32>, shared: Arc<RealtimeSharedState>) -> Self {
        let sr = shared.output_sample_rate_hz();
        Self {
            consumer,
            shared,
            fade: MicroFade::new(sr, 0.0),
            last_sr: sr,
            consumed_samples: 0,
        }
    }

    /// Drains all stale pre-seek/pre-switch samples below `stale_cutoff_samples` immediately.
    ///
    /// SAFETY: Must ONLY be called when the hardware RT callback is completely stopped
    /// (e.g. between closing an old stream and opening a new stream in `recover_stream`).
    pub fn discard_stale_now(&mut self) {
        let sr = self.shared.output_sample_rate_hz();
        let cutoff = self.shared.stale_cutoff_samples.load(Ordering::Acquire);
        if self.consumed_samples < cutoff {
            let need_drop = (cutoff - self.consumed_samples) as usize;
            let avail = self.consumer.slots();
            let to_drop = need_drop.min(avail) & !1;
            if to_drop > 0 {
                if let Ok(chunk) = self.consumer.read_chunk(to_drop) {
                    chunk.commit_all();
                    self.consumed_samples += to_drop as u64;
                }
            }
            self.fade = MicroFade::new(sr, 0.0);
            self.last_sr = sr;
        }
    }

    /// Hard-real-time audio callback fill function.
    ///
    /// - Zero mutex locks
    /// - Zero heap allocations
    /// - Zero I/O or logging
    /// - 5ms linear micro-fade preventing DC step clicks on pause/resume/seek
    #[inline]
    pub fn fill_stereo_output(&mut self, out_interleaved: &mut [f32]) {
        self.shared.callback_ticks.fetch_add(1, Ordering::Relaxed);
        let sr = self.shared.output_sample_rate_hz();
        if sr != self.last_sr {
            self.fade.set_sample_rate(sr);
            self.last_sr = sr;
        }

        // Drop only exact stale samples below cutoff without touching post-seek audio
        let cutoff = self.shared.stale_cutoff_samples.load(Ordering::Acquire);
        if self.consumed_samples < cutoff {
            let need_drop = (cutoff - self.consumed_samples) as usize;
            let avail = self.consumer.slots();
            let to_drop = need_drop.min(avail) & !1;
            if to_drop > 0 {
                if let Ok(chunk) = self.consumer.read_chunk(to_drop) {
                    chunk.commit_all();
                    self.consumed_samples += to_drop as u64;
                }
            }
            self.fade = MicroFade::new(sr, 0.0);
        }

        let playing = self.shared.playing.load(Ordering::Acquire);
        if playing {
            self.fade.fade_in();
        } else {
            self.fade.fade_out();
        }

        // Fast silence path when fully faded out and paused
        if !playing && self.fade.is_silent() {
            out_interleaved.fill(0.0);
            return;
        }

        let vol = self.shared.volume() * self.shared.duck_gain();
        let needed = out_interleaved.len();
        let available = self.consumer.slots();
        let to_read = needed.min(available) & !1; // Keep stereo pair alignment

        if to_read > 0 {
            if let Ok(chunk) = self.consumer.read_chunk(to_read) {
                let (s1, s2) = chunk.as_slices();
                out_interleaved[..s1.len()].copy_from_slice(s1);
                out_interleaved[s1.len()..s1.len() + s2.len()].copy_from_slice(s2);
                chunk.commit_all();
                self.consumed_samples += to_read as u64;
            }
        }

        // Fill tail silence & count xrun if underrun happened during active playback
        if to_read < needed {
            out_interleaved[to_read..].fill(0.0);
            if playing {
                self.shared.xrun_count.fetch_add(1, Ordering::Relaxed);
            }
        }

        // Apply master volume & 5ms anti-click micro-fade in-place
        for frame in out_interleaved.as_chunks_mut::<2>().0 {
            let g = self.fade.next_gain() * vol;
            frame[0] *= g;
            frame[1] *= g;
        }

        if to_read > 0 {
            self.shared
                .played_frames
                .fetch_add((to_read / 2) as u64, Ordering::Relaxed);
        }
    }
}

/// Allocates a matched SPSC producer/consumer pair and shared atomic state.
pub fn create_realtime_channel(
    capacity_samples: usize,
    initial_sample_rate_hz: u32,
) -> (Producer<f32>, RealtimeConsumer, Arc<RealtimeSharedState>) {
    let aligned_cap = (capacity_samples.max(4096)) & !1;
    let (prod, cons) = RingBuffer::<f32>::new(aligned_cap);
    let shared = Arc::new(RealtimeSharedState::new(initial_sample_rate_hz));
    let rt_cons = RealtimeConsumer::new(cons, Arc::clone(&shared));
    (prod, rt_cons, shared)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn duck_gain_scales_output_without_overwriting_volume() {
        let (mut prod, mut cons, shared) = create_realtime_channel(4096, 48_000);
        shared.set_volume(0.8);
        shared.set_duck_gain(0.25);
        shared.set_playing(true);

        // Push 1024 interleaved stereo samples (> 5 ms micro-fade at 48 kHz = 480 samples)
        let input = vec![1.0_f32; 1024];
        let mut chunk = prod.write_chunk(input.len()).unwrap();
        chunk.as_mut_slices().0.copy_from_slice(&input);
        chunk.commit_all();

        let mut out = vec![0.0_f32; 1024];
        cons.fill_stereo_output(&mut out);

        assert!((shared.volume() - 0.8).abs() < 1e-6);
        assert!((shared.duck_gain() - 0.25).abs() < 1e-6);
        // After micro-fade completes, steady-state sample equals 0.8 * 0.25 = 0.2
        assert!((out[out.len() - 1] - 0.2).abs() < 1e-4);

        shared.set_duck_gain(f32::NAN);
        assert!((shared.duck_gain() - 1.0).abs() < 1e-6);
    }

    #[test]
    fn starting_flag_defaults_false_and_toggles() {
        let (_, _, shared) = create_realtime_channel(4096, 48_000);
        assert!(!shared.is_starting());
        shared.set_starting(true);
        assert!(shared.is_starting());
        shared.set_starting(false);
        assert!(!shared.is_starting());
    }
}
