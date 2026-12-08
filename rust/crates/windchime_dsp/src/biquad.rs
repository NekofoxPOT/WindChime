//! 10-band GEQ / PEQ acoustic processing chain with `f64` Direct Form II Transposed
//! state variables and 10ms per-sample coefficient smoothing (doc/04 §5).

use std::f64::consts::PI;

use crate::{soft_limit_sample, EqBand, EQ_BAND_FREQUENCIES_HZ};

/// Smoothing window duration for live EQ coefficient transitions (10ms, doc/08 G5).
pub const COEFF_SMOOTH_SEC: f64 = 0.010;

/// Six RBJ Audio EQ Cookbook filter types (doc/04 §5).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum FilterKind {
    Peaking,
    LowShelf,
    HighShelf,
    LowPass,
    HighPass,
    Notch,
}

/// Normalized biquad transfer coefficients (`a0 = 1.0`).
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct BiquadCoeffs {
    pub b0: f64,
    pub b1: f64,
    pub b2: f64,
    pub a1: f64,
    pub a2: f64,
}

impl BiquadCoeffs {
    pub const IDENTITY: Self = Self {
        b0: 1.0,
        b1: 0.0,
        b2: 0.0,
        a1: 0.0,
        a2: 0.0,
    };

    /// Computes RBJ biquad coefficients with Nyquist safety clamping (`freq <= sr * 0.45`).
    pub fn design(
        kind: FilterKind,
        sample_rate_hz: f64,
        freq_hz: f64,
        gain_db: f64,
        q: f64,
    ) -> Self {
        if sample_rate_hz <= 0.0 || !freq_hz.is_finite() || !gain_db.is_finite() || !q.is_finite() {
            return Self::IDENTITY;
        }
        let max_freq = sample_rate_hz * 0.45;
        let clamped_freq = freq_hz.clamp(10.0, max_freq.max(10.0));
        let clamped_q = q.clamp(0.1, 20.0);
        let clamped_gain = gain_db.clamp(-24.0, 24.0);

        if matches!(
            kind,
            FilterKind::Peaking | FilterKind::LowShelf | FilterKind::HighShelf
        ) && clamped_gain.abs() < 1e-6
        {
            return Self::IDENTITY;
        }

        let w0 = 2.0 * PI * clamped_freq / sample_rate_hz;
        let cos_w0 = w0.cos();
        let sin_w0 = w0.sin();
        let alpha = sin_w0 / (2.0 * clamped_q);
        let a_amp = 10.0_f64.powf(clamped_gain / 40.0);

        let (b0, b1, b2, a0, a1, a2) = match kind {
            FilterKind::Peaking => (
                1.0 + alpha * a_amp,
                -2.0 * cos_w0,
                1.0 - alpha * a_amp,
                1.0 + alpha / a_amp,
                -2.0 * cos_w0,
                1.0 - alpha / a_amp,
            ),
            FilterKind::LowShelf => {
                let two_sqrt_a_alpha = 2.0 * a_amp.sqrt() * alpha;
                (
                    a_amp * ((a_amp + 1.0) - (a_amp - 1.0) * cos_w0 + two_sqrt_a_alpha),
                    2.0 * a_amp * ((a_amp - 1.0) - (a_amp + 1.0) * cos_w0),
                    a_amp * ((a_amp + 1.0) - (a_amp - 1.0) * cos_w0 - two_sqrt_a_alpha),
                    (a_amp + 1.0) + (a_amp - 1.0) * cos_w0 + two_sqrt_a_alpha,
                    -2.0 * ((a_amp - 1.0) + (a_amp + 1.0) * cos_w0),
                    (a_amp + 1.0) + (a_amp - 1.0) * cos_w0 - two_sqrt_a_alpha,
                )
            }
            FilterKind::HighShelf => {
                let two_sqrt_a_alpha = 2.0 * a_amp.sqrt() * alpha;
                (
                    a_amp * ((a_amp + 1.0) + (a_amp - 1.0) * cos_w0 + two_sqrt_a_alpha),
                    -2.0 * a_amp * ((a_amp - 1.0) + (a_amp + 1.0) * cos_w0),
                    a_amp * ((a_amp + 1.0) + (a_amp - 1.0) * cos_w0 - two_sqrt_a_alpha),
                    (a_amp + 1.0) - (a_amp - 1.0) * cos_w0 + two_sqrt_a_alpha,
                    2.0 * ((a_amp - 1.0) - (a_amp + 1.0) * cos_w0),
                    (a_amp + 1.0) - (a_amp - 1.0) * cos_w0 - two_sqrt_a_alpha,
                )
            }
            FilterKind::LowPass => (
                (1.0 - cos_w0) * 0.5,
                1.0 - cos_w0,
                (1.0 - cos_w0) * 0.5,
                1.0 + alpha,
                -2.0 * cos_w0,
                1.0 - alpha,
            ),
            FilterKind::HighPass => (
                (1.0 + cos_w0) * 0.5,
                -(1.0 + cos_w0),
                (1.0 + cos_w0) * 0.5,
                1.0 + alpha,
                -2.0 * cos_w0,
                1.0 - alpha,
            ),
            FilterKind::Notch => (
                1.0,
                -2.0 * cos_w0,
                1.0,
                1.0 + alpha,
                -2.0 * cos_w0,
                1.0 - alpha,
            ),
        };

        Self {
            b0: b0 / a0,
            b1: b1 / a0,
            b2: b2 / a0,
            a1: a1 / a0,
            a2: a2 / a0,
        }
    }

    /// Evaluates analytical magnitude response (in dB) at `freq_hz`.
    pub fn magnitude_db(&self, sample_rate_hz: f64, freq_hz: f64) -> f64 {
        let w = 2.0 * PI * freq_hz / sample_rate_hz;
        let cos1 = w.cos();
        let sin1 = w.sin();
        let cos2 = (2.0 * w).cos();
        let sin2 = (2.0 * w).sin();

        let num_re = self.b0 + self.b1 * cos1 + self.b2 * cos2;
        let num_im = -(self.b1 * sin1 + self.b2 * sin2);
        let den_re = 1.0 + self.a1 * cos1 + self.a2 * cos2;
        let den_im = -(self.a1 * sin1 + self.a2 * sin2);

        let num_sq = num_re * num_re + num_im * num_im;
        let den_sq = (den_re * den_re + den_im * den_im).max(1e-30);
        10.0 * (num_sq / den_sq).max(1e-30).log10()
    }
}

/// Stereo biquad section with `f64` Direct Form II Transposed state and per-sample smoothing.
#[derive(Debug, Clone)]
pub struct SmoothedBiquad {
    current: BiquadCoeffs,
    target: BiquadCoeffs,
    step: BiquadCoeffs,
    remaining_steps: u32,
    z1_l: f64,
    z2_l: f64,
    z1_r: f64,
    z2_r: f64,
}

impl Default for SmoothedBiquad {
    fn default() -> Self {
        Self::new(BiquadCoeffs::IDENTITY)
    }
}

impl SmoothedBiquad {
    pub fn new(initial: BiquadCoeffs) -> Self {
        Self {
            current: initial,
            target: initial,
            step: BiquadCoeffs {
                b0: 0.0,
                b1: 0.0,
                b2: 0.0,
                a1: 0.0,
                a2: 0.0,
            },
            remaining_steps: 0,
            z1_l: 0.0,
            z2_l: 0.0,
            z1_r: 0.0,
            z2_r: 0.0,
        }
    }

    /// Sets new target coefficients with linear smoothing over `smooth_samples` (never resets state!).
    pub fn set_target(&mut self, target: BiquadCoeffs, smooth_samples: u32) {
        self.target = target;
        if smooth_samples == 0 {
            self.current = target;
            self.remaining_steps = 0;
            return;
        }
        let inv = 1.0 / f64::from(smooth_samples);
        self.step = BiquadCoeffs {
            b0: (target.b0 - self.current.b0) * inv,
            b1: (target.b1 - self.current.b1) * inv,
            b2: (target.b2 - self.current.b2) * inv,
            a1: (target.a1 - self.current.a1) * inv,
            a2: (target.a2 - self.current.a2) * inv,
        };
        self.remaining_steps = smooth_samples;
    }

    /// Resets IIR delay lines (ONLY called on track change / seek flush, never on live EQ drag).
    pub fn reset_state(&mut self) {
        self.z1_l = 0.0;
        self.z2_l = 0.0;
        self.z1_r = 0.0;
        self.z2_r = 0.0;
    }

    pub fn target_coeffs(&self) -> BiquadCoeffs {
        self.target
    }

    #[inline]
    pub fn process_stereo(&mut self, left: f64, right: f64) -> (f64, f64) {
        if self.remaining_steps > 0 {
            self.remaining_steps -= 1;
            if self.remaining_steps == 0 {
                self.current = self.target;
            } else {
                self.current.b0 += self.step.b0;
                self.current.b1 += self.step.b1;
                self.current.b2 += self.step.b2;
                self.current.a1 += self.step.a1;
                self.current.a2 += self.step.a2;
            }
        }

        let c = self.current;
        let out_l = c.b0 * left + self.z1_l;
        self.z1_l = c.b1 * left - c.a1 * out_l + self.z2_l;
        self.z2_l = c.b2 * left - c.a2 * out_l;

        let out_r = c.b0 * right + self.z1_r;
        self.z1_r = c.b1 * right - c.a1 * out_r + self.z2_r;
        self.z2_r = c.b2 * right - c.a2 * out_r;

        (out_l, out_r)
    }
}

/// Complete 10-band GEQ/PEQ + Preamp + Soft Limiter chain (default Flat per D4).
#[derive(Debug, Clone)]
pub struct TenBandEqChain {
    sample_rate_hz: f64,
    enabled: bool,
    preamp_linear: f64,
    bands: [EqBand; 10],
    kinds: [FilterKind; 10],
    filters: [SmoothedBiquad; 10],
}

impl TenBandEqChain {
    pub fn new_flat(sample_rate_hz: u32) -> Self {
        let sr = f64::from(sample_rate_hz.max(8_000));
        let bands = EQ_BAND_FREQUENCIES_HZ.map(EqBand::flat);
        let kinds = [FilterKind::Peaking; 10];
        let filters = std::array::from_fn(|_| SmoothedBiquad::default());
        Self {
            sample_rate_hz: sr,
            enabled: false,
            preamp_linear: 1.0,
            bands,
            kinds,
            filters,
        }
    }

    pub fn is_enabled(&self) -> bool {
        self.enabled
    }

    pub fn set_enabled(&mut self, enabled: bool) {
        self.enabled = enabled;
    }

    pub fn set_preamp_db(&mut self, preamp_db: f64) {
        let clamped = preamp_db.clamp(-12.0, 12.0);
        self.preamp_linear = 10.0_f64.powf(clamped / 20.0);
    }

    /// Updates sample rate and recomputes all filter targets cleanly (e.g. on track change).
    pub fn set_sample_rate(&mut self, sample_rate_hz: u32) {
        self.sample_rate_hz = f64::from(sample_rate_hz.max(8_000));
        for i in 0..10 {
            let coeffs = BiquadCoeffs::design(
                self.kinds[i],
                self.sample_rate_hz,
                self.bands[i].frequency_hz,
                self.bands[i].gain_db,
                self.bands[i].q,
            );
            self.filters[i].set_target(coeffs, 0);
            self.filters[i].reset_state();
        }
    }

    /// Live-updates a single band with 10ms per-sample coefficient smoothing (zero click!).
    pub fn set_band(&mut self, index: usize, kind: FilterKind, band: EqBand) {
        if index >= 10 {
            return;
        }
        self.kinds[index] = kind;
        self.bands[index] = band;
        let smooth_samples = (self.sample_rate_hz * COEFF_SMOOTH_SEC).round().max(1.0) as u32;
        let target = BiquadCoeffs::design(
            kind,
            self.sample_rate_hz,
            band.frequency_hz,
            band.gain_db,
            band.q,
        );
        self.filters[index].set_target(target, smooth_samples);
    }

    pub fn reset_state(&mut self) {
        for f in &mut self.filters {
            f.reset_state();
        }
    }

    /// Evaluates combined analytical frequency response of preamp + all 10 bands at `freq_hz`.
    pub fn combined_magnitude_db(&self, freq_hz: f64) -> f64 {
        let mut total_db = 20.0 * self.preamp_linear.log10();
        for f in &self.filters {
            total_db += f.target_coeffs().magnitude_db(self.sample_rate_hz, freq_hz);
        }
        total_db
    }

    /// Processes interleaved stereo `f32` samples in-place (zero heap allocation).
    pub fn process_interleaved_stereo(&mut self, interleaved: &mut [f32]) {
        if !self.enabled {
            return;
        }
        let gain = self.preamp_linear;
        for frame in interleaved.as_chunks_mut::<2>().0 {
            let mut l = f64::from(frame[0]) * gain;
            let mut r = f64::from(frame[1]) * gain;
            for f in &mut self.filters {
                (l, r) = f.process_stereo(l, r);
            }
            frame[0] = soft_limit_sample(l as f32);
            frame[1] = soft_limit_sample(r as f32);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn peaking_eq_frequency_response_matches_target_within_half_db() {
        let mut eq = TenBandEqChain::new_flat(48_000);
        eq.set_enabled(true);
        eq.set_band(
            5,
            FilterKind::Peaking,
            EqBand {
                frequency_hz: 1_000.0,
                gain_db: 6.0,
                q: std::f64::consts::SQRT_2,
            },
        );

        let at_1k = eq.combined_magnitude_db(1_000.0);
        let at_50 = eq.combined_magnitude_db(50.0);
        assert!(
            (at_1k - 6.0).abs() < 0.05,
            "expected +6dB at 1kHz, got {at_1k}"
        );
        assert!(
            at_50.abs() < 0.1,
            "expected ~0dB far from 1kHz, got {at_50}"
        );
    }

    #[test]
    fn live_coefficient_smoothing_produces_no_click_discontinuity() {
        let sr = 48_000u32;
        let mut eq = TenBandEqChain::new_flat(sr);
        eq.set_enabled(true);

        // Warm up with a 440Hz sine wave
        let mut prev_l = 0.0f32;
        let mut max_jump = 0.0f32;
        for i in 0..2_000 {
            if i == 500 {
                // Abrupt +12 dB boost mid-stream (must smoothly ramp over 10ms)
                eq.set_band(
                    4,
                    FilterKind::Peaking,
                    EqBand {
                        frequency_hz: 500.0,
                        gain_db: 12.0,
                        q: 1.414,
                    },
                );
            }
            let t = f64::from(i) / f64::from(sr);
            let s = (2.0 * PI * 440.0 * t).sin() as f32 * 0.25;
            let mut frame = [s, s];
            eq.process_interleaved_stereo(&mut frame);
            if i > 0 {
                max_jump = max_jump.max((frame[0] - prev_l).abs());
            }
            prev_l = frame[0];
        }
        assert!(
            max_jump < 0.15,
            "unexpected click discontinuity during live EQ change: max_jump={max_jump}"
        );
    }
}
