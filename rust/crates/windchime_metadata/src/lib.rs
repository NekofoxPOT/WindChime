//! Audio metadata, DSF/DFF spec classification, and content fingerprint contracts
//! for WindChime (铃音).

/// Supported container/codec families (replaces legacy string matching).
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum AudioFormat {
    Flac,
    Wav,
    Alac,
    Aiff,
    Mp3,
    Aac,
    OggVorbis,
    Dsf,
    Dff,
    Unknown,
}

impl AudioFormat {
    pub fn from_extension(ext: &str) -> Self {
        match ext
            .trim()
            .trim_start_matches('.')
            .to_ascii_lowercase()
            .as_str()
        {
            "flac" => Self::Flac,
            "wav" => Self::Wav,
            "alac" => Self::Alac,
            "aif" | "aiff" => Self::Aiff,
            "mp3" => Self::Mp3,
            "aac" | "m4a" => Self::Aac,
            "ogg" | "oga" => Self::OggVorbis,
            "dsf" => Self::Dsf,
            "dff" => Self::Dff,
            _ => Self::Unknown,
        }
    }

    pub const fn is_dsd(&self) -> bool {
        matches!(self, Self::Dsf | Self::Dff)
    }
}

/// Quality tier badge derived purely from numerical stream parameters.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum QualityBadge {
    Standard,
    HiRes,
    Dsd,
}

/// Numeric Hi-Res / DSD classification:
/// - DSD container (`dsf` / `dff`) -> [`QualityBadge::Dsd`]
/// - PCM with `sample_rate_hz > 48_000` or `bit_depth >= 24` -> [`QualityBadge::HiRes`]
/// - Otherwise -> [`QualityBadge::Standard`]
pub const fn classify_quality(
    format: AudioFormat,
    sample_rate_hz: u32,
    bit_depth: u16,
) -> QualityBadge {
    if format.is_dsd() {
        QualityBadge::Dsd
    } else if sample_rate_hz > 48_000 || bit_depth >= 24 {
        QualityBadge::HiRes
    } else {
        QualityBadge::Standard
    }
}

/// 32-byte BLAKE3 composite content fingerprint (file size + head/mid/tail 16KB windows).
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub struct ContentFingerprint(pub [u8; 32]);

impl ContentFingerprint {
    pub fn to_hex(&self) -> String {
        let mut out = String::with_capacity(64);
        for byte in self.0 {
            use std::fmt::Write;
            let _ = write!(&mut out, "{byte:02x}");
        }
        out
    }
}

/// Strongly-typed metadata payload replacing legacy `meta[0][5]` positional arrays.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct TrackMetadata {
    pub title: String,
    pub artists: Vec<String>,
    pub album: String,
    pub album_artist: String,
    pub genre: String,
    pub format: AudioFormat,
    pub duration_ms: u64,
    pub sample_rate_hz: u32,
    pub bit_depth: u16,
    pub bitrate_kbps: u32,
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn quality_classification_uses_numeric_thresholds() {
        assert_eq!(
            classify_quality(AudioFormat::Flac, 44_100, 16),
            QualityBadge::Standard
        );
        assert_eq!(
            classify_quality(AudioFormat::Flac, 48_000, 24),
            QualityBadge::HiRes
        );
        assert_eq!(
            classify_quality(AudioFormat::Wav, 96_000, 16),
            QualityBadge::HiRes
        );
        assert_eq!(
            classify_quality(AudioFormat::Dsf, 2_822_400, 1),
            QualityBadge::Dsd
        );
        assert_eq!(
            classify_quality(AudioFormat::from_extension(".DFF"), 5_644_800, 1),
            QualityBadge::Dsd
        );
    }

    #[test]
    fn fingerprint_hex_formatting_is_lowercase_64_chars() {
        let fp = ContentFingerprint([0xab; 32]);
        let hex = fp.to_hex();
        assert_eq!(hex.len(), 64);
        assert!(hex.starts_with("abababab"));
    }
}
