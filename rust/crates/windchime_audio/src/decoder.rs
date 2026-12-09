//! Unified PCM/Lossy (Symphonia) and real-time streaming DSD (`.dsf` / `.dff`) decoders.
//!
//! Zero temporary WAV files: DSD bitstreams are demodulated on-the-fly through
//! [`windchime_dsp::StereoDsdDemodulator`].

use std::fs::File;
use std::io::{Read, Seek, SeekFrom};
use std::path::Path;

use symphonia::core::audio::SampleBuffer;
use symphonia::core::codecs::{Decoder, DecoderOptions, CODEC_TYPE_NULL};
use symphonia::core::errors::Error as SymphoniaError;
use symphonia::core::formats::{FormatOptions, FormatReader, SeekMode, SeekTo};
use symphonia::core::io::MediaSourceStream;
use symphonia::core::meta::MetadataOptions;
use symphonia::core::probe::Hint;
use symphonia::core::units::Time;
use windchime_dsp::{AudioSpec, DsdBitOrder, StereoDsdDemodulator};

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum DecodeOutcome {
    /// Decoded `frames` stereo PCM frames (`frames * 2` interleaved `f32` samples appended).
    Frames(usize),
    /// Reached natural end of stream.
    Eof,
}

#[derive(Debug)]
pub enum AudioDecodeError {
    Io(std::io::Error),
    UnsupportedFormat(String),
    DsdDisabled,
    DstUnsupported,
    Codec(String),
}

impl std::fmt::Display for AudioDecodeError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            Self::Io(e) => write!(f, "audio file I/O error: {e}"),
            Self::UnsupportedFormat(msg) => write!(f, "unsupported audio format: {msg}"),
            Self::DsdDisabled => write!(f, "DSD playback is disabled in settings"),
            Self::DstUnsupported => {
                write!(f, "compressed DST (.dst/DST DFF) is not supported in v1")
            }
            Self::Codec(msg) => write!(f, "decoder error: {msg}"),
        }
    }
}

impl std::error::Error for AudioDecodeError {}

impl From<std::io::Error> for AudioDecodeError {
    fn from(value: std::io::Error) -> Self {
        Self::Io(value)
    }
}

/// Unified streaming decoder emitting interleaved stereo `f32` PCM frames.
pub trait AudioDecoder: Send {
    fn output_spec(&self) -> AudioSpec;
    fn source_sample_rate_hz(&self) -> u32;
    fn duration_ms(&self) -> u64;
    fn position_ms(&self) -> u64;
    fn decode_next_stereo(
        &mut self,
        out_interleaved: &mut Vec<f32>,
    ) -> Result<DecodeOutcome, AudioDecodeError>;
    fn seek_ms(&mut self, position_ms: u64) -> Result<u64, AudioDecodeError>;
}

/// Opens the appropriate decoder (`DsdStreamDecoder` for `.dsf`/`.dff`, `SymphoniaDecoder` for PCM/lossy).
pub fn open_decoder(
    path: &Path,
    dsd_enabled: bool,
) -> Result<Box<dyn AudioDecoder>, AudioDecodeError> {
    let ext = path
        .extension()
        .and_then(|e| e.to_str())
        .map(str::to_ascii_lowercase)
        .unwrap_or_default();

    match ext.as_str() {
        "dst" => Err(AudioDecodeError::DstUnsupported),
        "dsf" => {
            if !dsd_enabled {
                return Err(AudioDecodeError::DsdDisabled);
            }
            Ok(Box::new(DsfStreamDecoder::open(path)?))
        }
        "dff" => {
            if !dsd_enabled {
                return Err(AudioDecodeError::DsdDisabled);
            }
            Ok(Box::new(DffStreamDecoder::open(path)?))
        }
        _ => Ok(Box::new(SymphoniaDecoder::open(path)?)),
    }
}

// ============================================================================
// 1. Symphonia Decoder (FLAC / ALAC / WAV / AIFF / MP3 / AAC / M4A / OGG)
// ============================================================================

pub struct SymphoniaDecoder {
    format: Box<dyn FormatReader>,
    decoder: Box<dyn Decoder>,
    track_id: u32,
    sample_rate_hz: u32,
    time_base: Option<symphonia::core::units::TimeBase>,
    bit_depth: u16,
    duration_ms: u64,
    decoded_frames: u64,
    sample_buf: Option<SampleBuffer<f32>>,
}

impl SymphoniaDecoder {
    pub fn open(path: &Path) -> Result<Self, AudioDecodeError> {
        let file = File::open(path)?;
        let mss = MediaSourceStream::new(Box::new(file), Default::default());
        let mut hint = Hint::new();
        if let Some(ext) = path.extension().and_then(|e| e.to_str()) {
            hint.with_extension(ext);
        }

        let probed = symphonia::default::get_probe()
            .format(
                &hint,
                mss,
                &FormatOptions {
                    enable_gapless: true,
                    ..Default::default()
                },
                &MetadataOptions::default(),
            )
            .map_err(|e| AudioDecodeError::UnsupportedFormat(e.to_string()))?;

        let format = probed.format;
        let track = format
            .tracks()
            .iter()
            .find(|t| t.codec_params.codec != CODEC_TYPE_NULL)
            .ok_or_else(|| {
                AudioDecodeError::UnsupportedFormat("no supported audio track".into())
            })?;

        let track_id = track.id;
        let params = track.codec_params.clone();
        let sample_rate_hz = params.sample_rate.unwrap_or(44_100);
        let time_base = params.time_base;
        let bit_depth = params.bits_per_sample.unwrap_or(16) as u16;
        let duration_ms = params
            .n_frames
            .and_then(|n| {
                n.saturating_mul(1_000)
                    .checked_div(u64::from(sample_rate_hz))
            })
            .unwrap_or(0);

        let decoder = symphonia::default::get_codecs()
            .make(&params, &DecoderOptions::default())
            .map_err(|e| AudioDecodeError::Codec(e.to_string()))?;

        Ok(Self {
            format,
            decoder,
            track_id,
            sample_rate_hz,
            time_base,
            bit_depth,
            duration_ms,
            decoded_frames: 0,
            sample_buf: None,
        })
    }
}

impl AudioDecoder for SymphoniaDecoder {
    fn output_spec(&self) -> AudioSpec {
        AudioSpec::new(self.sample_rate_hz, 2, self.bit_depth)
    }

    fn source_sample_rate_hz(&self) -> u32 {
        self.sample_rate_hz
    }

    fn duration_ms(&self) -> u64 {
        self.duration_ms
    }

    fn position_ms(&self) -> u64 {
        self.decoded_frames
            .saturating_mul(1_000)
            .checked_div(u64::from(self.sample_rate_hz))
            .unwrap_or(0)
    }

    fn decode_next_stereo(
        &mut self,
        out_interleaved: &mut Vec<f32>,
    ) -> Result<DecodeOutcome, AudioDecodeError> {
        loop {
            let packet = match self.format.next_packet() {
                Ok(p) => p,
                Err(SymphoniaError::IoError(err))
                    if err.kind() == std::io::ErrorKind::UnexpectedEof =>
                {
                    return Ok(DecodeOutcome::Eof);
                }
                Err(SymphoniaError::ResetRequired) => {
                    self.decoder.reset();
                    continue;
                }
                Err(err) => return Err(AudioDecodeError::Codec(err.to_string())),
            };

            if packet.track_id() != self.track_id {
                continue;
            }

            let decoded = match self.decoder.decode(&packet) {
                Ok(buf) => buf,
                Err(SymphoniaError::DecodeError(_)) => continue, // Skip corrupted packet gracefully
                Err(err) => return Err(AudioDecodeError::Codec(err.to_string())),
            };

            let spec = *decoded.spec();
            let channels = spec.channels.count().max(1);
            let frame_count = decoded.frames();
            if frame_count == 0 {
                continue;
            }

            let need_realloc = self
                .sample_buf
                .as_ref()
                .is_none_or(|b| b.capacity() < decoded.capacity());
            if need_realloc {
                self.sample_buf = Some(SampleBuffer::<f32>::new(decoded.capacity() as u64, spec));
            }
            let buf = self.sample_buf.as_mut().unwrap();
            buf.copy_interleaved_ref(decoded);
            let samples = buf.samples();

            out_interleaved.reserve(frame_count * 2);
            match channels {
                1 => {
                    for &mono in samples {
                        out_interleaved.push(mono);
                        out_interleaved.push(mono);
                    }
                }
                2 => {
                    out_interleaved.extend_from_slice(samples);
                }
                ch => {
                    for frame in samples.chunks_exact(ch) {
                        out_interleaved.push(frame[0]);
                        out_interleaved.push(frame[1]);
                    }
                }
            }

            self.decoded_frames = self.decoded_frames.saturating_add(frame_count as u64);
            return Ok(DecodeOutcome::Frames(frame_count));
        }
    }

    fn seek_ms(&mut self, position_ms: u64) -> Result<u64, AudioDecodeError> {
        let clamped_ms = if self.duration_ms > 0 {
            position_ms.min(self.duration_ms)
        } else {
            position_ms
        };
        let target_time = Time::new(clamped_ms / 1_000, (clamped_ms % 1_000) as f64 / 1_000.0);
        let seeked = self
            .format
            .seek(
                SeekMode::Accurate,
                SeekTo::Time {
                    time: target_time,
                    track_id: Some(self.track_id),
                },
            )
            .or_else(|_| {
                self.format.seek(
                    SeekMode::Coarse,
                    SeekTo::Time {
                        time: target_time,
                        track_id: Some(self.track_id),
                    },
                )
            })
            .map_err(|e| AudioDecodeError::Codec(format!("seek failed: {e}")))?;

        self.decoder.reset();
        let actual_ms = if let Some(tb) = self.time_base {
            let t = tb.calc_time(seeked.actual_ts);
            (t.seconds.saturating_mul(1_000)).saturating_add((t.frac * 1_000.0).round() as u64)
        } else {
            seeked
                .actual_ts
                .saturating_mul(1_000)
                .checked_div(u64::from(self.sample_rate_hz))
                .unwrap_or(clamped_ms)
        };
        self.decoded_frames = actual_ms
            .saturating_mul(u64::from(self.sample_rate_hz))
            .checked_div(1_000)
            .unwrap_or(0);
        Ok(actual_ms)
    }
}

// ============================================================================
// 2. Native Real-Time DSF Stream Decoder (0 MB WAV cache)
// ============================================================================

pub struct DsfStreamDecoder {
    file: File,
    channels: usize,
    dsd_sample_rate_hz: u32,
    block_size_per_channel: usize,
    data_start: u64,
    data_bytes_total: u64,
    bytes_consumed: u64,
    total_dsd_samples: u64,
    demod: StereoDsdDemodulator,
    block_buf: Vec<u8>,
}

impl DsfStreamDecoder {
    pub fn open(path: &Path) -> Result<Self, AudioDecodeError> {
        let mut file = File::open(path)?;
        let file_len = file.metadata()?.len();
        let mut header = [0u8; 92];
        file.read_exact(&mut header).map_err(|_| {
            AudioDecodeError::UnsupportedFormat("DSF file shorter than 92-byte header".into())
        })?;

        if &header[0..4] != b"DSD " || &header[28..32] != b"fmt " || &header[80..84] != b"data" {
            return Err(AudioDecodeError::UnsupportedFormat(
                "invalid DSF chunk headers".into(),
            ));
        }

        let channels = u32::from_le_bytes(header[52..56].try_into().unwrap()).max(1) as usize;
        let dsd_sample_rate_hz =
            u32::from_le_bytes(header[56..60].try_into().unwrap()).max(2_822_400);
        let bits_per_sample = u32::from_le_bytes(header[60..64].try_into().unwrap());
        let total_dsd_samples = u64::from_le_bytes(header[64..72].try_into().unwrap());
        let block_size_per_channel =
            (u32::from_le_bytes(header[72..76].try_into().unwrap()) as usize).clamp(16, 65_536);
        let data_chunk_size = u64::from_le_bytes(header[84..92].try_into().unwrap());

        let data_start = 92u64;
        let declared_payload = data_chunk_size.saturating_sub(12);
        let max_payload = file_len.saturating_sub(data_start);
        let data_bytes_total = declared_payload.min(max_payload);

        let bit_order = if bits_per_sample == 8 {
            DsdBitOrder::MsbFirst
        } else {
            DsdBitOrder::LsbFirst
        };

        // Pick half-band stages so DSD64 -> 88.2kHz (2 stages), DSD128 -> 176.4kHz (2 stages)
        let hb_stages = if dsd_sample_rate_hz >= 11_289_600 {
            3
        } else {
            2
        };
        let demod = StereoDsdDemodulator::new(dsd_sample_rate_hz, bit_order, hb_stages, 6.0);

        Ok(Self {
            file,
            channels,
            dsd_sample_rate_hz,
            block_size_per_channel,
            data_start,
            data_bytes_total,
            bytes_consumed: 0,
            total_dsd_samples,
            demod,
            block_buf: vec![0u8; block_size_per_channel * channels],
        })
    }
}

impl AudioDecoder for DsfStreamDecoder {
    fn output_spec(&self) -> AudioSpec {
        AudioSpec::new(self.demod.output_sample_rate_hz(), 2, 32)
    }

    fn source_sample_rate_hz(&self) -> u32 {
        self.dsd_sample_rate_hz
    }

    fn duration_ms(&self) -> u64 {
        self.total_dsd_samples
            .saturating_mul(1_000)
            .checked_div(u64::from(self.dsd_sample_rate_hz))
            .unwrap_or(0)
    }

    fn position_ms(&self) -> u64 {
        let bits_per_ch = (self.bytes_consumed / (self.channels as u64)).saturating_mul(8);
        bits_per_ch
            .saturating_mul(1_000)
            .checked_div(u64::from(self.dsd_sample_rate_hz))
            .unwrap_or(0)
    }

    fn decode_next_stereo(
        &mut self,
        out_interleaved: &mut Vec<f32>,
    ) -> Result<DecodeOutcome, AudioDecodeError> {
        let remaining = self.data_bytes_total.saturating_sub(self.bytes_consumed);
        let block_bytes = (self.block_size_per_channel * self.channels) as u64;
        if remaining < block_bytes {
            return Ok(DecodeOutcome::Eof);
        }

        self.file.read_exact(&mut self.block_buf)?;
        self.bytes_consumed += block_bytes;

        let before = out_interleaved.len();
        let left = &self.block_buf[..self.block_size_per_channel];
        let right = if self.channels >= 2 {
            &self.block_buf[self.block_size_per_channel..self.block_size_per_channel * 2]
        } else {
            left
        };
        self.demod
            .process_planar_bytes(left, right, out_interleaved);
        let frames = (out_interleaved.len() - before) / 2;
        Ok(DecodeOutcome::Frames(frames))
    }

    fn seek_ms(&mut self, position_ms: u64) -> Result<u64, AudioDecodeError> {
        let clamped_ms = position_ms.min(self.duration_ms());
        let target_dsd_bits =
            (clamped_ms.saturating_mul(u64::from(self.dsd_sample_rate_hz))) / 1_000;
        let target_bytes_per_ch = target_dsd_bits / 8;
        let block_idx = target_bytes_per_ch / (self.block_size_per_channel as u64);
        let block_bytes = (self.block_size_per_channel * self.channels) as u64;
        let byte_offset = (block_idx * block_bytes).min(self.data_bytes_total);

        self.file
            .seek(SeekFrom::Start(self.data_start + byte_offset))?;
        self.bytes_consumed = byte_offset;
        self.demod.reset();
        Ok(self.position_ms())
    }
}

// ============================================================================
// 3. Native Real-Time DFF (DSDIFF) Stream Decoder (0 MB WAV cache)
// ============================================================================

pub struct DffStreamDecoder {
    file: File,
    channels: usize,
    dsd_sample_rate_hz: u32,
    data_start: u64,
    data_bytes_total: u64,
    bytes_consumed: u64,
    demod: StereoDsdDemodulator,
    read_buf: Vec<u8>,
}

impl DffStreamDecoder {
    pub fn open(path: &Path) -> Result<Self, AudioDecodeError> {
        let mut file = File::open(path)?;
        let file_len = file.metadata()?.len();
        let mut magic = [0u8; 16];
        file.read_exact(&mut magic).map_err(|_| {
            AudioDecodeError::UnsupportedFormat("DFF file shorter than 16 bytes".into())
        })?;
        if &magic[0..4] != b"FRM8" || &magic[12..16] != b"DSD " {
            return Err(AudioDecodeError::UnsupportedFormat(
                "invalid DFF magic header".into(),
            ));
        }

        let mut dsd_sample_rate_hz = 2_822_400u32;
        let mut channels = 2usize;
        let mut data_start = 0u64;
        let mut data_bytes_total = 0u64;

        let mut pos = 16u64;
        while pos + 12 <= file_len {
            file.seek(SeekFrom::Start(pos))?;
            let mut hdr = [0u8; 12];
            if file.read_exact(&mut hdr).is_err() {
                break;
            }
            let id = &hdr[0..4];
            let size = u64::from_be_bytes(hdr[4..12].try_into().unwrap());
            let body_start = pos + 12;
            let next_pos = body_start.saturating_add(size + (size & 1));

            match id {
                b"PROP" if size >= 4 => {
                    let mut ptype = [0u8; 4];
                    if file.read_exact(&mut ptype).is_ok() && &ptype == b"SND " {
                        let mut sub_pos = body_start + 4;
                        let prop_end = body_start.saturating_add(size).min(file_len);
                        while sub_pos + 12 <= prop_end {
                            file.seek(SeekFrom::Start(sub_pos))?;
                            let mut sh = [0u8; 12];
                            if file.read_exact(&mut sh).is_err() {
                                break;
                            }
                            let sid = &sh[0..4];
                            let ssize = u64::from_be_bytes(sh[4..12].try_into().unwrap());
                            let snext = (sub_pos + 12).saturating_add(ssize + (ssize & 1));
                            match sid {
                                b"FS  " if ssize >= 4 => {
                                    let mut b = [0u8; 4];
                                    if file.read_exact(&mut b).is_ok() {
                                        dsd_sample_rate_hz = u32::from_be_bytes(b).max(2_822_400);
                                    }
                                }
                                b"CHNL" if ssize >= 2 => {
                                    let mut b = [0u8; 2];
                                    if file.read_exact(&mut b).is_ok() {
                                        channels = (u16::from_be_bytes(b) as usize).max(1);
                                    }
                                }
                                b"CMPR" if ssize >= 4 => {
                                    let mut b = [0u8; 4];
                                    if file.read_exact(&mut b).is_ok() && &b == b"DST " {
                                        return Err(AudioDecodeError::DstUnsupported);
                                    }
                                }
                                _ => {}
                            }
                            if snext <= sub_pos {
                                break;
                            }
                            sub_pos = snext;
                        }
                    }
                }
                b"DST " => return Err(AudioDecodeError::DstUnsupported),
                b"DSD " => {
                    data_start = body_start;
                    data_bytes_total = size.min(file_len.saturating_sub(body_start));
                    break;
                }
                _ => {}
            }

            if next_pos <= pos {
                break;
            }
            pos = next_pos;
        }

        if data_start == 0 || data_bytes_total == 0 {
            return Err(AudioDecodeError::UnsupportedFormat(
                "DFF file missing DSD audio chunk".into(),
            ));
        }

        file.seek(SeekFrom::Start(data_start))?;
        let hb_stages = if dsd_sample_rate_hz >= 11_289_600 {
            3
        } else {
            2
        };
        let demod =
            StereoDsdDemodulator::new(dsd_sample_rate_hz, DsdBitOrder::MsbFirst, hb_stages, 6.0);

        Ok(Self {
            file,
            channels,
            dsd_sample_rate_hz,
            data_start,
            data_bytes_total,
            bytes_consumed: 0,
            demod,
            read_buf: vec![0u8; 4096 * channels],
        })
    }
}

impl AudioDecoder for DffStreamDecoder {
    fn output_spec(&self) -> AudioSpec {
        AudioSpec::new(self.demod.output_sample_rate_hz(), 2, 32)
    }

    fn source_sample_rate_hz(&self) -> u32 {
        self.dsd_sample_rate_hz
    }

    fn duration_ms(&self) -> u64 {
        let bits_per_ch = (self.data_bytes_total / (self.channels as u64)).saturating_mul(8);
        bits_per_ch
            .saturating_mul(1_000)
            .checked_div(u64::from(self.dsd_sample_rate_hz))
            .unwrap_or(0)
    }

    fn position_ms(&self) -> u64 {
        let bits_per_ch = (self.bytes_consumed / (self.channels as u64)).saturating_mul(8);
        bits_per_ch
            .saturating_mul(1_000)
            .checked_div(u64::from(self.dsd_sample_rate_hz))
            .unwrap_or(0)
    }

    fn decode_next_stereo(
        &mut self,
        out_interleaved: &mut Vec<f32>,
    ) -> Result<DecodeOutcome, AudioDecodeError> {
        let remaining = self.data_bytes_total.saturating_sub(self.bytes_consumed);
        let frame_stride = self.channels as u64;
        if remaining < frame_stride {
            return Ok(DecodeOutcome::Eof);
        }

        let to_read = (remaining.min(self.read_buf.len() as u64) / frame_stride) * frame_stride;
        if to_read == 0 {
            return Ok(DecodeOutcome::Eof);
        }
        let slice = &mut self.read_buf[..to_read as usize];
        self.file.read_exact(slice)?;
        self.bytes_consumed += to_read;

        let before = out_interleaved.len();
        if self.channels == 2 {
            self.demod.process_interleaved_bytes(slice, out_interleaved);
        } else {
            // Downmix arbitrary channel count to L/R first 2 channels
            let mut stereo_bytes = Vec::with_capacity((slice.len() / self.channels) * 2);
            for frame in slice.chunks_exact(self.channels) {
                stereo_bytes.push(frame[0]);
                stereo_bytes.push(if self.channels > 1 {
                    frame[1]
                } else {
                    frame[0]
                });
            }
            self.demod
                .process_interleaved_bytes(&stereo_bytes, out_interleaved);
        }

        let frames = (out_interleaved.len() - before) / 2;
        Ok(DecodeOutcome::Frames(frames))
    }

    fn seek_ms(&mut self, position_ms: u64) -> Result<u64, AudioDecodeError> {
        let clamped_ms = position_ms.min(self.duration_ms());
        let target_bits = (clamped_ms.saturating_mul(u64::from(self.dsd_sample_rate_hz))) / 1_000;
        let target_bytes = (target_bits / 8) * (self.channels as u64);
        let aligned = (target_bytes / (self.channels as u64)) * (self.channels as u64);
        let byte_offset = aligned.min(self.data_bytes_total);

        self.file
            .seek(SeekFrom::Start(self.data_start + byte_offset))?;
        self.bytes_consumed = byte_offset;
        self.demod.reset();
        Ok(self.position_ms())
    }
}
