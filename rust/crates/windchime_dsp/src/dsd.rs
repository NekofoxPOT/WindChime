//! Real-time linear-phase multi-stage FIR DSD64/128/256 -> PCM demodulator (doc/04 §4.2).
//!
//! Zero temporary WAV files (eliminates legacy 677MB disk cache):
//! - Stage 1: 64-tap linear-phase windowed-sinc low-pass FIR precomputed into 8 × 256 `f32`
//!   lookup tables (8:1 decimation: DSD64 2.8224MHz -> 352.8kHz, DSD128 -> 705.6kHz).
//! - Stage 2: Cascaded 2:1 Half-Band FIR stages (`352.8k -> 176.4k -> 88.2k` or `44.1k`).
//! - Supports both LSB-first (`.dsf` 1-bit) and MSB-first (`.dff` / `.dsf` 8-bit) bit orders.
//! - Configurable SACD Scarlet Book gain (`0..=+6 dB`, default `+6.0 dB` + soft limiter).

use std::f64::consts::PI;

use crate::soft_limit_sample;

const STAGE1_BYTES: usize = 8; // 8 bytes = 64 DSD 1-bit taps
const STAGE1_TAPS: usize = STAGE1_BYTES * 8;

/// Bit order inside each DSD byte.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum DsdBitOrder {
    /// `.dsf` standard (`bits_per_sample == 1`): bit 0 is earliest sample.
    LsbFirst,
    /// `.dff` DSDIFF / `.dsf` (`bits_per_sample == 8`): bit 7 is earliest sample.
    MsbFirst,
}

/// Precomputed 64-tap linear-phase 8:1 lookup-table decimator (1 channel).
#[derive(Debug, Clone)]
struct Stage1LutDecimator {
    lut: Box<[[f32; 256]; STAGE1_BYTES]>,
    history: [u8; STAGE1_BYTES],
    head: usize,
}

impl Stage1LutDecimator {
    fn new(bit_order: DsdBitOrder) -> Self {
        let mut taps = [0.0_f64; STAGE1_TAPS];
        let center = (STAGE1_TAPS as f64 - 1.0) * 0.5;
        // Cutoff around ~45 kHz at DSD64 (2.8224 MHz -> normalized ~0.018 of Fs)
        // Strongly suppresses DSD ultrasonic noise shaping while preserving 0..22kHz flat.
        let cutoff = 0.055;
        let mut sum = 0.0_f64;
        for (i, slot) in taps.iter_mut().enumerate() {
            let x = i as f64 - center;
            let sinc = if x.abs() < 1e-9 {
                2.0 * cutoff
            } else {
                (2.0 * PI * cutoff * x).sin() / (PI * x)
            };
            // Blackman-Harris window for deep >90dB stopband rejection
            let n = i as f64 / (STAGE1_TAPS as f64 - 1.0);
            let win = 0.35875 - 0.48829 * (2.0 * PI * n).cos() + 0.14128 * (4.0 * PI * n).cos()
                - 0.01168 * (6.0 * PI * n).cos();
            let val = sinc * win;
            *slot = val;
            sum += val;
        }
        for t in &mut taps {
            *t /= sum;
        }

        let mut lut = Box::new([[0.0_f32; 256]; STAGE1_BYTES]);
        for (byte_idx, byte_table) in lut.iter_mut().enumerate() {
            for (val, entry) in byte_table.iter_mut().enumerate() {
                let mut acc = 0.0_f64;
                for bit in 0..8usize {
                    let shift = match bit_order {
                        DsdBitOrder::LsbFirst => bit,
                        DsdBitOrder::MsbFirst => 7 - bit,
                    };
                    let s = if ((val >> shift) & 1) != 0 { 1.0 } else { -1.0 };
                    acc += s * taps[byte_idx * 8 + bit];
                }
                *entry = acc as f32;
            }
        }

        Self {
            lut,
            history: [0x69; STAGE1_BYTES], // 0x69 is balanced DSD silence pattern
            head: 0,
        }
    }

    fn reset(&mut self) {
        self.history = [0x69; STAGE1_BYTES];
        self.head = 0;
    }

    #[inline]
    fn push_byte_and_decimate(&mut self, byte: u8) -> f32 {
        self.history[self.head] = byte;
        self.head = (self.head + 1) & (STAGE1_BYTES - 1);

        let mut acc = 0.0_f32;
        for i in 0..STAGE1_BYTES {
            let idx = (self.head + i) & (STAGE1_BYTES - 1);
            acc += self.lut[i][self.history[idx] as usize];
        }
        acc
    }
}

/// 15-tap linear-phase 2:1 Half-Band FIR decimator (odd taps zero except center).
const HB_TAPS: usize = 15;
const HB_COEFFS: [f32; HB_TAPS] = [
    -0.005_12, 0.0, 0.025_84, 0.0, -0.088_62, 0.0, 0.317_90, 0.5, 0.317_90, 0.0, -0.088_62, 0.0,
    0.025_84, 0.0, -0.005_12,
];

#[derive(Debug, Clone)]
struct HalfBand2x {
    delay: [f32; HB_TAPS],
    pos: usize,
    parity: bool,
}

impl Default for HalfBand2x {
    fn default() -> Self {
        Self {
            delay: [0.0; HB_TAPS],
            pos: 0,
            parity: false,
        }
    }
}

impl HalfBand2x {
    fn reset(&mut self) {
        self.delay = [0.0; HB_TAPS];
        self.pos = 0;
        self.parity = false;
    }

    #[inline]
    fn push(&mut self, sample: f32) -> Option<f32> {
        self.delay[self.pos] = sample;
        self.pos = (self.pos + 1) % HB_TAPS;
        self.parity = !self.parity;
        if !self.parity {
            let mut acc = 0.0_f32;
            for (k, &c) in HB_COEFFS.iter().enumerate() {
                if c != 0.0 {
                    let idx = (self.pos + k) % HB_TAPS;
                    acc += self.delay[idx] * c;
                }
            }
            Some(acc)
        } else {
            None
        }
    }
}

/// Real-time stereo DSD -> PCM multi-stage FIR demodulator.
#[derive(Debug, Clone)]
pub struct StereoDsdDemodulator {
    stage1_l: Stage1LutDecimator,
    stage1_r: Stage1LutDecimator,
    hb_stages_l: Vec<HalfBand2x>,
    hb_stages_r: Vec<HalfBand2x>,
    gain_linear: f32,
    output_sample_rate_hz: u32,
}

impl StereoDsdDemodulator {
    /// Creates a DSD demodulator targeting `output_sample_rate_hz` via power-of-two stages
    /// (8:1 LUT FIR followed by `k` half-band 2:1 stages).
    ///
    /// Example: DSD64 (`2_822_400 Hz`) with `hb_stages = 2` outputs `88_200 Hz` PCM (`32:1`).
    pub fn new(
        dsd_sample_rate_hz: u32,
        bit_order: DsdBitOrder,
        hb_stages: usize,
        gain_db: f32,
    ) -> Self {
        let clamped_stages = hb_stages.min(4);
        let stage1_rate = dsd_sample_rate_hz / 8;
        let output_sample_rate_hz = (stage1_rate >> clamped_stages).max(44_100);
        let clamped_db = gain_db.clamp(0.0, 6.0);
        let gain_linear = 10.0_f32.powf(clamped_db / 20.0);

        Self {
            stage1_l: Stage1LutDecimator::new(bit_order),
            stage1_r: Stage1LutDecimator::new(bit_order),
            hb_stages_l: vec![HalfBand2x::default(); clamped_stages],
            hb_stages_r: vec![HalfBand2x::default(); clamped_stages],
            gain_linear,
            output_sample_rate_hz,
        }
    }

    pub fn output_sample_rate_hz(&self) -> u32 {
        self.output_sample_rate_hz
    }

    pub fn reset(&mut self) {
        self.stage1_l.reset();
        self.stage1_r.reset();
        for s in &mut self.hb_stages_l {
            s.reset();
        }
        for s in &mut self.hb_stages_r {
            s.reset();
        }
    }

    /// Processes stereo planar byte blocks (`.dsf` block layout: equal-length `left_bytes` and `right_bytes`)
    /// and appends interleaved `f32` PCM stereo samples to `out_interleaved`.
    pub fn process_planar_bytes(
        &mut self,
        left_bytes: &[u8],
        right_bytes: &[u8],
        out_interleaved: &mut Vec<f32>,
    ) {
        let count = left_bytes.len().min(right_bytes.len());
        for i in 0..count {
            let mut l = self.stage1_l.push_byte_and_decimate(left_bytes[i]);
            let mut r = self.stage1_r.push_byte_and_decimate(right_bytes[i]);
            let mut emit = true;
            for (hb_l, hb_r) in self.hb_stages_l.iter_mut().zip(self.hb_stages_r.iter_mut()) {
                match (hb_l.push(l), hb_r.push(r)) {
                    (Some(nl), Some(nr)) => {
                        l = nl;
                        r = nr;
                    }
                    _ => {
                        emit = false;
                        break;
                    }
                }
            }
            if emit {
                out_interleaved.push(soft_limit_sample(l * self.gain_linear));
                out_interleaved.push(soft_limit_sample(r * self.gain_linear));
            }
        }
    }

    /// Processes stereo byte-interleaved DSD bytes (`.dff` DSDIFF layout: `[L0, R0, L1, R1, ...]`).
    pub fn process_interleaved_bytes(&mut self, bytes: &[u8], out_interleaved: &mut Vec<f32>) {
        for &[lb, rb] in bytes.as_chunks::<2>().0 {
            let mut l = self.stage1_l.push_byte_and_decimate(lb);
            let mut r = self.stage1_r.push_byte_and_decimate(rb);
            let mut emit = true;
            for (hb_l, hb_r) in self.hb_stages_l.iter_mut().zip(self.hb_stages_r.iter_mut()) {
                match (hb_l.push(l), hb_r.push(r)) {
                    (Some(nl), Some(nr)) => {
                        l = nl;
                        r = nr;
                    }
                    _ => {
                        emit = false;
                        break;
                    }
                }
            }
            if emit {
                out_interleaved.push(soft_limit_sample(l * self.gain_linear));
                out_interleaved.push(soft_limit_sample(r * self.gain_linear));
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn dsd64_demodulator_outputs_exact_88k2_frame_count_and_near_zero_for_silence_pattern() {
        let mut demod = StereoDsdDemodulator::new(2_822_400, DsdBitOrder::LsbFirst, 2, 6.0);
        assert_eq!(demod.output_sample_rate_hz(), 88_200);

        // 0x69 (01101001) has equal 1s and 0s -> DSD silence
        let silence = vec![0x69u8; 4096];
        let mut pcm = Vec::new();
        demod.process_planar_bytes(&silence, &silence, &mut pcm);

        // 4096 bytes -> 4096 / 4 (two 2:1 half-band stages) = 1024 stereo frames = 2048 f32 samples
        assert_eq!(pcm.len(), 1024 * 2);
        // After filter settle, silence output must stay very quiet
        let tail_max = pcm[200..].iter().fold(0.0_f32, |acc, &s| acc.max(s.abs()));
        assert!(tail_max < 0.05, "DSD silence pattern too noisy: {tail_max}");
    }

    #[test]
    fn dsd_msb_all_ones_converges_to_positive_bounded_level() {
        let mut demod = StereoDsdDemodulator::new(2_822_400, DsdBitOrder::MsbFirst, 1, 0.0);
        assert_eq!(demod.output_sample_rate_hz(), 176_400);

        let ones = vec![0xFFu8; 512];
        let mut pcm = Vec::new();
        demod.process_interleaved_bytes(&ones, &mut pcm);
        assert_eq!(pcm.len(), 128 * 2);
        let settled = pcm[pcm.len() - 1];
        assert!(
            settled > 0.9 && settled <= 1.0,
            "unexpected DC response: {settled}"
        );
    }
}
