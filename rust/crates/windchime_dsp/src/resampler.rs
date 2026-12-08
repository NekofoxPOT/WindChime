//! Clock-family-aware sample rate negotiation (doc/04 §2.3) and stateful windowed-sinc
//! stereo streaming resampler.

use std::f64::consts::PI;

const HALF_TAPS: usize = 8; // 16-tap Hann-windowed sinc kernel

/// Selects the optimal hardware output sample rate following WindChime's audiophile
/// **44.1 kHz / 48 kHz same-clock-family integer-multiple preference** (doc/04 §2.3):
///
/// 1. Exact match (`source_hz` is directly supported).
/// 2. Highest integer divisor in the same clock family (e.g. `352.8k -> 176.4k`, `384k -> 192k`).
/// 3. Lowest integer multiple in the same clock family (e.g. `44.1k -> 88.2k` if 44.1k unsupported).
/// 4. Closest available rate (preferring `>= source_hz` when possible).
pub fn negotiate_output_sample_rate(source_hz: u32, supported_rates: &[u32]) -> u32 {
    if supported_rates.is_empty() || source_hz == 0 {
        return source_hz.max(48_000);
    }

    // 1. Exact match
    if supported_rates.contains(&source_hz) {
        return source_hz;
    }

    // 2. Highest integer divisor in the same clock family (exact 2:1 / 4:1 downsampling)
    if let Some(&best_div) = supported_rates
        .iter()
        .filter(|&&r| r > 0 && r < source_hz && source_hz.is_multiple_of(r))
        .max()
    {
        return best_div;
    }

    // 3. Lowest integer multiple in the same clock family (exact 1:2 upsampling)
    if let Some(&best_mul) = supported_rates
        .iter()
        .filter(|&&r| r > source_hz && r.is_multiple_of(source_hz))
        .min()
    {
        return best_mul;
    }

    // 4. Same clock family (44.1k or 48k) highest available <= source or closest
    let src_44k1 = source_hz.is_multiple_of(44_100);
    let src_48k = source_hz.is_multiple_of(48_000);
    if src_44k1 || src_48k {
        if let Some(&same_fam) = supported_rates
            .iter()
            .filter(|&&r| {
                r > 0
                    && ((src_44k1 && r.is_multiple_of(44_100))
                        || (src_48k && r.is_multiple_of(48_000)))
            })
            .min_by_key(|&&r| r.abs_diff(source_hz))
        {
            return same_fam;
        }
    }

    // 5. Fallback: closest supported rate overall
    *supported_rates
        .iter()
        .min_by_key(|&&r| r.abs_diff(source_hz))
        .unwrap_or(&48_000)
}

/// Stateful stereo windowed-sinc streaming resampler (zero-copy passthrough when `in == out`).
#[derive(Debug, Clone)]
pub struct StereoResampler {
    in_rate: u32,
    out_rate: u32,
    step: f64,
    phase: f64,
    history: Vec<[f32; 2]>,
    cutoff: f64,
}

impl StereoResampler {
    pub fn new(in_rate: u32, out_rate: u32) -> Self {
        let in_r = in_rate.max(8_000);
        let out_r = out_rate.max(8_000);
        let step = f64::from(in_r) / f64::from(out_r);
        let cutoff = if step > 1.0 { 0.92 / step } else { 0.98 };
        Self {
            in_rate: in_r,
            out_rate: out_r,
            step,
            phase: HALF_TAPS as f64,
            history: vec![[0.0, 0.0]; HALF_TAPS * 2],
            cutoff,
        }
    }

    pub fn is_passthrough(&self) -> bool {
        self.in_rate == self.out_rate
    }

    pub fn reset(&mut self) {
        self.phase = HALF_TAPS as f64;
        self.history.clear();
        self.history.resize(HALF_TAPS * 2, [0.0, 0.0]);
    }

    /// Resamples interleaved stereo `input` frames and appends interleaved stereo samples into `output`.
    pub fn process_interleaved(&mut self, input: &[f32], output: &mut Vec<f32>) {
        if input.is_empty() {
            return;
        }
        if self.is_passthrough() {
            output.extend_from_slice(input);
            return;
        }

        for &[l, r] in input.as_chunks::<2>().0 {
            self.history.push([l, r]);
        }

        let max_phase = (self.history.len().saturating_sub(HALF_TAPS + 1)) as f64;
        while self.phase < max_phase {
            let center = self.phase.floor() as isize;
            let frac = self.phase - (center as f64);

            let mut acc_l = 0.0_f64;
            let mut acc_r = 0.0_f64;
            let mut weight_sum = 0.0_f64;

            for tap in -((HALF_TAPS as isize) - 1)..=(HALF_TAPS as isize) {
                let idx = (center + tap) as usize;
                let x = (tap as f64) - frac;
                let w = windowed_sinc(x, self.cutoff);
                let frame = self.history[idx];
                acc_l += f64::from(frame[0]) * w;
                acc_r += f64::from(frame[1]) * w;
                weight_sum += w;
            }

            let norm = if weight_sum.abs() > 1e-9 {
                1.0 / weight_sum
            } else {
                1.0
            };
            output.push((acc_l * norm) as f32);
            output.push((acc_r * norm) as f32);
            self.phase += self.step;
        }

        // Trim consumed history while retaining `HALF_TAPS * 2` lookbehind frames
        let consumed = (self.phase.floor() as usize).saturating_sub(HALF_TAPS);
        if consumed > 0 && consumed < self.history.len() {
            self.history.drain(0..consumed);
            self.phase -= consumed as f64;
        }
    }
}

#[inline]
fn windowed_sinc(x: f64, cutoff: f64) -> f64 {
    let radius = HALF_TAPS as f64;
    if x.abs() >= radius {
        return 0.0;
    }
    let sinc = if x.abs() < 1e-9 {
        cutoff
    } else {
        let px = PI * x * cutoff;
        px.sin() / (PI * x)
    };
    // Hann window over [-radius, +radius]
    let hann = 0.5 * (1.0 + (PI * x / radius).cos());
    sinc * hann
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn sample_rate_negotiation_prefers_same_clock_family_integer_ratios() {
        let dac_rates = [44_100, 48_000, 88_200, 96_000, 176_400, 192_000];
        // 352.8kHz MUST pick 176.4kHz (2:1 exact), NOT 192kHz!
        assert_eq!(negotiate_output_sample_rate(352_800, &dac_rates), 176_400);
        // 384kHz MUST pick 192kHz (2:1 exact)
        assert_eq!(negotiate_output_sample_rate(384_000, &dac_rates), 192_000);
        // Exact match preserved
        assert_eq!(negotiate_output_sample_rate(96_000, &dac_rates), 96_000);
        // Phone mixer fixed at 48kHz falls back cleanly
        assert_eq!(negotiate_output_sample_rate(44_100, &[48_000]), 48_000);
    }

    #[test]
    fn stereo_resampler_preserves_duration_and_signal_integrity() {
        let mut rs = StereoResampler::new(44_100, 48_000);
        let in_frames = 4_410; // 100ms @ 44.1kHz
        let mut input = Vec::with_capacity(in_frames * 2);
        for i in 0..in_frames {
            let s = (2.0 * PI * 1_000.0 * (i as f64) / 44_100.0).sin() as f32 * 0.5;
            input.push(s);
            input.push(-s);
        }
        let mut out = Vec::new();
        rs.process_interleaved(&input, &mut out);
        let out_frames = out.len() / 2;
        assert!(
            (out_frames as i32 - 4_800).abs() <= 20,
            "expected ~4800 output frames for 100ms @ 48kHz, got {out_frames}"
        );
        assert!(out.iter().all(|s| s.is_finite() && s.abs() <= 0.6));
    }
}
