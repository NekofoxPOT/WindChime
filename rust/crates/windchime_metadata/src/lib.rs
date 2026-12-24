//! Audio metadata, DSF/DFF spec classification, BLAKE3 composite content fingerprinting,
//! multi-value artist splitting, and unified tag/cover extraction for WindChime (铃音).

pub mod extractor;
pub mod lyrics;

pub use extractor::{
    extract_audio_metadata, is_supported_audio_path, ExtractedAudioFile, MetadataError,
};
pub use lyrics::{
    decode_lyrics_bytes, extract_embedded_lyrics, load_sidecar_lrc, parse_lyrics_text,
    resolve_track_lyrics, LyricLine, LyricsSourceKind, LyricsSourcePriority, ResolvedTrackLyrics,
};

use std::fs::File;
use std::io::{Read, Seek, SeekFrom};
use std::path::Path;

/// Sampling window size (16 KiB) for composite content fingerprinting (doc/05 §3.1).
pub const FINGERPRINT_WINDOW_BYTES: usize = 16 * 1024;

/// Built-in non-splittable artist/band whitelist (doc/05 §3.4).
pub const BUILTIN_ARTIST_WHITELIST: &[&str] = &[
    "AC/DC",
    "22/7",
    "Earth, Wind & Fire",
    "Simon & Garfunkel",
    "Guns N' Roses",
    "Above & Beyond",
    "Of Monsters and Men",
    "Hall & Oates",
    "Florence + The Machine",
    "BUMP OF CHICKEN",
    "fripSide",
    "Mili",
    "YOASOBI",
    "m-flo",
    "sajou no hana",
    "CLARI/S",
];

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

    pub const fn as_str(&self) -> &'static str {
        match self {
            Self::Flac => "flac",
            Self::Wav => "wav",
            Self::Alac => "alac",
            Self::Aiff => "aiff",
            Self::Mp3 => "mp3",
            Self::Aac => "aac",
            Self::OggVorbis => "ogg",
            Self::Dsf => "dsf",
            Self::Dff => "dff",
            Self::Unknown => "unknown",
        }
    }

    pub const fn is_dsd(&self) -> bool {
        matches!(self, Self::Dsf | Self::Dff)
    }

    pub const fn is_lossless(&self) -> bool {
        matches!(
            self,
            Self::Flac | Self::Wav | Self::Alac | Self::Aiff | Self::Dsf | Self::Dff
        )
    }
}

/// Quality tier badge derived purely from numerical stream parameters.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum QualityBadge {
    Standard,
    HiRes,
    Dsd,
}

/// Numeric Hi-Res / DSD classification (doc/04 §3.2):
/// - DSD container (`dsf` / `dff`) -> [`QualityBadge::Dsd`]
/// - Lossless PCM with `(bit_depth >= 24 && sample_rate_hz >= 44_100) || sample_rate_hz > 48_000` -> [`QualityBadge::HiRes`]
/// - Otherwise -> [`QualityBadge::Standard`]
pub const fn classify_quality(
    format: AudioFormat,
    sample_rate_hz: u32,
    bit_depth: u16,
) -> QualityBadge {
    if format.is_dsd() {
        QualityBadge::Dsd
    } else if format.is_lossless()
        && ((bit_depth >= 24 && sample_rate_hz >= 44_100) || sample_rate_hz > 48_000)
    {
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

    /// Computes a composite BLAKE3 fingerprint from an in-memory buffer.
    ///
    /// Matches [`compute_content_fingerprint`] byte-for-byte.
    pub fn from_bytes(bytes: &[u8]) -> Self {
        let len = bytes.len() as u64;
        let mut hasher = blake3::Hasher::new();
        hasher.update(&len.to_le_bytes());

        if bytes.len() <= FINGERPRINT_WINDOW_BYTES * 3 {
            hasher.update(bytes);
        } else {
            let head = &bytes[..FINGERPRINT_WINDOW_BYTES];
            let mid_start = (bytes.len() - FINGERPRINT_WINDOW_BYTES) / 2;
            let mid = &bytes[mid_start..mid_start + FINGERPRINT_WINDOW_BYTES];
            let tail = &bytes[bytes.len() - FINGERPRINT_WINDOW_BYTES..];
            hasher.update(head);
            hasher.update(mid);
            hasher.update(tail);
        }

        Self(*hasher.finalize().as_bytes())
    }
}

/// Computes the `<0.2ms` composite BLAKE3 content fingerprint of an on-disk audio file:
/// `BLAKE3(file_size_le_u64 || head 16KB || middle 16KB || tail 16KB)`.
/// Files `<= 48KB` hash the entire file contents.
pub fn compute_content_fingerprint(path: &Path) -> std::io::Result<ContentFingerprint> {
    let mut file = File::open(path)?;
    let file_len = file.metadata()?.len();
    let mut hasher = blake3::Hasher::new();
    hasher.update(&file_len.to_le_bytes());

    let threshold = (FINGERPRINT_WINDOW_BYTES * 3) as u64;
    if file_len <= threshold {
        let mut all = Vec::with_capacity(file_len as usize);
        file.read_to_end(&mut all)?;
        hasher.update(&all);
    } else {
        let mut buf = vec![0u8; FINGERPRINT_WINDOW_BYTES];

        // Head 16KB
        file.read_exact(&mut buf)?;
        hasher.update(&buf);

        // Middle 16KB
        let mid_offset = (file_len - FINGERPRINT_WINDOW_BYTES as u64) / 2;
        file.seek(SeekFrom::Start(mid_offset))?;
        file.read_exact(&mut buf)?;
        hasher.update(&buf);

        // Tail 16KB
        let tail_offset = file_len - FINGERPRINT_WINDOW_BYTES as u64;
        file.seek(SeekFrom::Start(tail_offset))?;
        file.read_exact(&mut buf)?;
        hasher.update(&buf);
    }

    Ok(ContentFingerprint(*hasher.finalize().as_bytes()))
}

/// Splits a raw multi-artist tag string into normalized individual artists while preserving
/// whitelisted band/group names (doc/05 §3.4).
pub fn split_artists(raw: &str, extra_whitelist: &[String]) -> Vec<String> {
    let trimmed = raw.trim();
    if trimmed.is_empty() {
        return vec!["未知歌手".to_string()];
    }

    if is_whitelisted_artist(trimmed, extra_whitelist) {
        return vec![trimmed.to_string()];
    }

    // Normalize case-insensitive collaboration tokens into a sentinel delimiter,
    // without breaking whitelisted segments.
    let mut parts: Vec<String> = vec![trimmed.to_string()];
    let delimiters = [
        " / ", "/", "、", "; ", ";", " feat. ", " ft. ", " Feat. ", " Ft. ", " FEAT. ", " FT. ",
    ];

    for delim in delimiters {
        let mut next_parts = Vec::with_capacity(parts.len());
        for part in parts {
            if is_whitelisted_artist(&part, extra_whitelist) {
                next_parts.push(part);
                continue;
            }
            for piece in part.split(delim) {
                let p = piece.trim();
                if !p.is_empty() {
                    next_parts.push(p.to_string());
                }
            }
        }
        parts = next_parts;
    }

    let mut deduped: Vec<String> = Vec::with_capacity(parts.len());
    for artist in parts {
        if !deduped
            .iter()
            .any(|existing| existing.eq_ignore_ascii_case(&artist))
        {
            deduped.push(artist);
        }
    }

    if deduped.is_empty() {
        vec!["未知歌手".to_string()]
    } else {
        deduped
    }
}

fn is_whitelisted_artist(candidate: &str, extra_whitelist: &[String]) -> bool {
    let trimmed = candidate.trim();
    BUILTIN_ARTIST_WHITELIST
        .iter()
        .any(|w| w.eq_ignore_ascii_case(trimmed))
        || extra_whitelist
            .iter()
            .any(|w| w.trim().eq_ignore_ascii_case(trimmed))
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
            classify_quality(AudioFormat::Mp3, 48_000, 24),
            QualityBadge::Standard
        );
        assert_eq!(
            classify_quality(AudioFormat::Flac, 44_100, 24),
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
    fn composite_fingerprint_matches_between_file_and_memory_for_large_and_small_files() {
        let small = b"short lossless test fixture";
        let large: Vec<u8> = (0..(128 * 1024)).map(|i| (i % 251) as u8).collect();

        let dir = std::env::temp_dir().join(format!("windchime_fp_test_{}", std::process::id()));
        let _ = std::fs::create_dir_all(&dir);
        let small_path = dir.join("small.flac");
        let large_path = dir.join("large.flac");
        std::fs::write(&small_path, small).unwrap();
        std::fs::write(&large_path, &large).unwrap();

        assert_eq!(
            compute_content_fingerprint(&small_path).unwrap(),
            ContentFingerprint::from_bytes(small)
        );
        let large_fp = compute_content_fingerprint(&large_path).unwrap();
        assert_eq!(large_fp, ContentFingerprint::from_bytes(&large));
        assert_eq!(large_fp.to_hex().len(), 64);

        // Mutating tail byte must alter fingerprint
        let mut modified = large.clone();
        *modified.last_mut().unwrap() ^= 0xFF;
        assert_ne!(large_fp, ContentFingerprint::from_bytes(&modified));

        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn artist_splitter_handles_collaborations_and_preserves_whitelists() {
        assert_eq!(
            split_artists("周杰伦 / 费玉清", &[]),
            vec!["周杰伦", "费玉清"]
        );
        assert_eq!(
            split_artists("Aimer feat. SawanoHiroyuki[nZk]; LiSA", &[]),
            vec!["Aimer", "SawanoHiroyuki[nZk]", "LiSA"]
        );
        assert_eq!(split_artists("AC/DC", &[]), vec!["AC/DC"]);
        assert_eq!(split_artists("22/7", &[]), vec!["22/7"]);
        assert_eq!(
            split_artists("Custom/Band", &["Custom/Band".to_string()]),
            vec!["Custom/Band"]
        );
        assert_eq!(split_artists("   ", &[]), vec!["未知歌手"]);
    }
}
