//! Pure-Rust, zero-I/O DSP primitives for WindChime (铃音).
//!
//! Covers 10-band GEQ/PEQ (`f64` Direct Form II Transposed + 10ms coefficient smoothing),
//! DSD64/128/256 real-time multi-stage linear-phase FIR decimation, clock-family sample-rate
//! negotiation & stereo windowed-sinc resampling, 5ms anti-click micro-fade, and soft limiting.

pub mod biquad;
pub mod dsd;
pub mod fade;
pub mod resampler;

pub use biquad::{BiquadCoeffs, FilterKind, SmoothedBiquad, TenBandEqChain, COEFF_SMOOTH_SEC};
pub use dsd::{DsdBitOrder, StereoDsdDemodulator};
pub use fade::{MicroFade, MICRO_FADE_MS};
pub use resampler::{negotiate_output_sample_rate, StereoResampler};

/// Standard 10-band ISO graphic equalizer center frequencies (Hz).
pub const EQ_BAND_FREQUENCIES_HZ: [f64; 10] = [
    31.0, 62.0, 125.0, 250.0, 500.0, 1_000.0, 2_000.0, 4_000.0, 8_000.0, 16_000.0,
];

/// Basic PCM stream format description shared across DSP and audio output layers.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct AudioSpec {
    pub sample_rate_hz: u32,
    pub channels: u16,
    pub bit_depth: u16,
}

impl AudioSpec {
    pub const fn new(sample_rate_hz: u32, channels: u16, bit_depth: u16) -> Self {
        Self {
            sample_rate_hz,
            channels,
            bit_depth,
        }
    }

    /// Returns whether the sample rate belongs to the 44.1 kHz clock family.
    pub const fn is_44k1_family(&self) -> bool {
        self.sample_rate_hz > 0 && self.sample_rate_hz.is_multiple_of(44_100)
    }

    /// Returns whether the sample rate belongs to the 48 kHz clock family.
    pub const fn is_48k_family(&self) -> bool {
        self.sample_rate_hz > 0 && self.sample_rate_hz.is_multiple_of(48_000)
    }
}

/// Parameters for a single parametric/graphic EQ band.
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct EqBand {
    pub frequency_hz: f64,
    pub gain_db: f64,
    pub q: f64,
}

impl EqBand {
    pub const fn flat(frequency_hz: f64) -> Self {
        Self {
            frequency_hz,
            gain_db: 0.0,
            q: std::f64::consts::SQRT_2,
        }
    }
}

/// Default flat 10-band EQ profile (enabled in DSP chain with 0 dB gain per D4).
pub fn default_flat_eq() -> [EqBand; 10] {
    EQ_BAND_FREQUENCIES_HZ.map(EqBand::flat)
}

/// Soft clipper / limiter keeping output samples strictly inside `[-1.0, 1.0]`.
#[inline]
pub fn soft_limit_sample(sample: f32) -> f32 {
    if !sample.is_finite() {
        return 0.0;
    }
    if sample.abs() <= 0.95 {
        sample
    } else {
        let sign = sample.signum();
        let excess = (sample.abs() - 0.95) / 0.05;
        sign * (0.95 + 0.05 * excess.tanh())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn clock_family_detection_matches_standard_rates() {
        assert!(AudioSpec::new(44_100, 2, 16).is_44k1_family());
        assert!(AudioSpec::new(176_400, 2, 24).is_44k1_family());
        assert!(!AudioSpec::new(48_000, 2, 24).is_44k1_family());

        assert!(AudioSpec::new(48_000, 2, 24).is_48k_family());
        assert!(AudioSpec::new(192_000, 2, 24).is_48k_family());
        assert!(!AudioSpec::new(44_100, 2, 16).is_48k_family());
    }

    #[test]
    fn default_eq_is_ten_band_flat() {
        let bands = default_flat_eq();
        assert_eq!(bands.len(), 10);
        assert!(bands.iter().all(|b| b.gain_db == 0.0));
        assert_eq!(bands[0].frequency_hz, 31.0);
        assert_eq!(bands[9].frequency_hz, 16_000.0);
    }

    #[test]
    fn soft_limiter_is_transparent_below_knee_and_bounded_above() {
        assert_eq!(soft_limit_sample(0.5), 0.5);
        assert_eq!(soft_limit_sample(-0.95), -0.95);
        assert!(soft_limit_sample(2.0) <= 1.0);
        assert!(soft_limit_sample(-2.0) >= -1.0);
        assert_eq!(soft_limit_sample(f32::NAN), 0.0);
    }
}
