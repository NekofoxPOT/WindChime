//! Hard-real-time 5ms linear micro fade-in / fade-out envelope (doc/04 §2.3).
//!
//! Zero locks, zero heap allocations — safe inside audio hardware callbacks to prevent
//! DC step clicks on pause, resume, seek, and track switches.

/// Default micro-fade duration (5ms).
pub const MICRO_FADE_MS: u32 = 5;

#[derive(Debug, Clone, Copy, PartialEq)]
pub struct MicroFade {
    gain: f32,
    target: f32,
    step_per_frame: f32,
}

impl MicroFade {
    pub fn new(sample_rate_hz: u32, initial_gain: f32) -> Self {
        let frames = ((u64::from(sample_rate_hz.max(8_000)) * u64::from(MICRO_FADE_MS)) / 1_000)
            .max(1) as f32;
        let clamped = initial_gain.clamp(0.0, 1.0);
        Self {
            gain: clamped,
            target: clamped,
            step_per_frame: 1.0 / frames,
        }
    }

    pub fn set_sample_rate(&mut self, sample_rate_hz: u32) {
        self.set_duration_ms(sample_rate_hz, MICRO_FADE_MS);
    }

    /// Configures fade ramp duration (clamped to `5..=1000` ms) with zero allocations.
    pub fn set_duration_ms(&mut self, sample_rate_hz: u32, duration_ms: u32) {
        let dur = duration_ms.clamp(MICRO_FADE_MS, 1_000);
        let frames =
            ((u64::from(sample_rate_hz.max(8_000)) * u64::from(dur)) / 1_000).max(1) as f32;
        self.step_per_frame = 1.0 / frames;
    }

    pub fn fade_in(&mut self) {
        self.target = 1.0;
    }

    pub fn fade_out(&mut self) {
        self.target = 0.0;
    }

    pub fn is_silent(&self) -> bool {
        self.target == 0.0 && self.gain <= 1e-6
    }

    #[inline]
    pub fn next_gain(&mut self) -> f32 {
        if (self.gain - self.target).abs() <= self.step_per_frame * 1.001 {
            self.gain = self.target;
        } else if self.gain < self.target {
            self.gain = (self.gain + self.step_per_frame).min(1.0);
        } else {
            self.gain = (self.gain - self.step_per_frame).max(0.0);
        }
        self.gain
    }

    /// Applies the micro-fade ramp in-place to interleaved stereo frames.
    #[inline]
    pub fn apply_stereo(&mut self, interleaved: &mut [f32]) {
        for frame in interleaved.as_chunks_mut::<2>().0 {
            let g = self.next_gain();
            frame[0] *= g;
            frame[1] *= g;
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn micro_fade_ramps_smoothly_between_zero_and_unity_over_5ms() {
        let mut fade = MicroFade::new(48_000, 0.0);
        assert!(fade.is_silent());
        fade.fade_in();

        let mut buf = vec![1.0f32; 240 * 2]; // 240 frames = 5ms @ 48kHz
        fade.apply_stereo(&mut buf);
        assert!(buf[0] < 0.02);
        assert!((buf[buf.len() - 1] - 1.0).abs() < 1e-5);

        fade.fade_out();
        let mut out_buf = vec![1.0f32; 240 * 2];
        fade.apply_stereo(&mut out_buf);
        assert!(fade.is_silent());
        assert_eq!(out_buf[out_buf.len() - 1], 0.0);

        // Configurable longer fade duration (100ms @ 48kHz = 4800 frames)
        let mut long_fade = MicroFade::new(48_000, 0.0);
        long_fade.set_duration_ms(48_000, 100);
        long_fade.fade_in();
        let mut half = vec![1.0f32; 2400 * 2];
        long_fade.apply_stereo(&mut half);
        assert!(
            (half.last().copied().unwrap_or(0.0) - 0.5).abs() < 0.02,
            "100ms fade at 50ms midpoint should be ~0.5"
        );
    }
}
