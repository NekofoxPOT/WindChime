//! Unified metadata & cover art extraction for PCM, lossy, and DSD (`.dsf` / `.dff`)
//! audio files (doc/05 §3.5).
//!
//! - PCM / lossy formats use `lofty` (ID3v1/v2, FLAC Vorbis/Picture, MP4/M4A, Ogg, WAV, AIFF).
//! - `.dsf` parses native `DSD `/`fmt `/`data` chunks and follows `metadata_offset` to parse
//!   trailing ID3v2 tags + embedded APIC artwork.
//! - `.dff` parses big-endian DSDIFF (`FRM8`/`PROP`/`FS  `/`CHNL`/`DSD `/`DST `) chunks and
//!   cleanly flags compressed `DST ` streams (unsupported in v1 per C10).
//! - Falls back to same-directory sidecar artwork (`cover.*` / `folder.*` / `front.*`).

use std::fs::File;
use std::io::{Cursor, Read, Seek, SeekFrom};
use std::path::Path;

use lofty::config::{ParseOptions, ParsingMode};
use lofty::file::{AudioFile, FileType, TaggedFileExt};
use lofty::prelude::{Accessor, ItemKey};
use lofty::probe::Probe;

use crate::{compute_content_fingerprint, split_artists, AudioFormat, ContentFingerprint};

const SIDECAR_COVER_NAMES: &[&str] = &[
    "cover.jpg",
    "cover.jpeg",
    "cover.png",
    "cover.webp",
    "folder.jpg",
    "folder.jpeg",
    "folder.png",
    "folder.webp",
    "front.jpg",
    "front.jpeg",
    "front.png",
    "front.webp",
];

/// Complete extracted metadata + optional raw cover bytes for one audio file.
#[derive(Debug, Clone)]
pub struct ExtractedAudioFile {
    pub file_name: String,
    pub file_size: u64,
    pub fingerprint: ContentFingerprint,
    pub format: AudioFormat,
    pub codec: String,
    pub channels: u16,
    pub sample_rate_hz: u32,
    pub bit_depth: u16,
    pub bitrate_bps: u32,
    pub duration_ms: u64,
    pub title: String,
    pub artist_display: String,
    pub artists: Vec<String>,
    pub album_name: String,
    pub album_artist: String,
    pub genre: String,
    pub track_number: Option<u32>,
    pub disc_number: Option<u32>,
    pub year: Option<i32>,
    pub cover_bytes: Option<Vec<u8>>,
    pub has_embedded_lyrics: bool,
    pub is_dst_compressed: bool,
}

#[derive(Debug)]
pub enum MetadataError {
    Io(std::io::Error),
    UnsupportedExtension(String),
    InvalidContainer(String),
}

impl std::fmt::Display for MetadataError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            Self::Io(e) => write!(f, "metadata I/O error: {e}"),
            Self::UnsupportedExtension(ext) => write!(f, "unsupported audio extension: {ext}"),
            Self::InvalidContainer(msg) => write!(f, "invalid audio container: {msg}"),
        }
    }
}

impl std::error::Error for MetadataError {}

impl From<std::io::Error> for MetadataError {
    fn from(value: std::io::Error) -> Self {
        Self::Io(value)
    }
}

/// Returns whether a path has a supported v1 audio extension.
pub fn is_supported_audio_path(path: &Path) -> bool {
    path.extension()
        .and_then(|e| e.to_str())
        .map(AudioFormat::from_extension)
        .is_some_and(|fmt| fmt != AudioFormat::Unknown)
}

/// Extracts metadata, BLAKE3 content fingerprint, and embedded/sidecar cover art from `path`.
pub fn extract_audio_metadata(path: &Path) -> Result<ExtractedAudioFile, MetadataError> {
    let ext = path
        .extension()
        .and_then(|e| e.to_str())
        .unwrap_or_default();
    let format = AudioFormat::from_extension(ext);
    if format == AudioFormat::Unknown {
        return Err(MetadataError::UnsupportedExtension(ext.to_string()));
    }

    let file_size = std::fs::metadata(path)?.len();
    let file_name = extract_filename_stem(path);
    let fingerprint = compute_content_fingerprint(path)?;

    let mut extracted = match format {
        AudioFormat::Dsf => extract_dsf(path, file_name, file_size, fingerprint)?,
        AudioFormat::Dff => extract_dff(path, file_name, file_size, fingerprint)?,
        _ => extract_with_lofty(path, format, file_name, file_size, fingerprint),
    };

    if extracted.cover_bytes.is_none() {
        extracted.cover_bytes = find_sidecar_cover(path);
    }

    Ok(extracted)
}

fn extract_with_lofty(
    path: &Path,
    format: AudioFormat,
    file_name: String,
    file_size: u64,
    fingerprint: ContentFingerprint,
) -> ExtractedAudioFile {
    let mut out = default_extracted(file_name, file_size, fingerprint, format);

    // Content-sniff file type with relaxed parsing (handles `.alac`, `.oga`, mismatched
    // extensions, and files with leading junk bytes); fallback to tag-only read if properties fail.
    let relaxed_opts = ParseOptions::new()
        .parsing_mode(ParsingMode::Relaxed)
        .max_junk_bytes(65_536);
    let tags_only_opts = ParseOptions::new()
        .parsing_mode(ParsingMode::Relaxed)
        .max_junk_bytes(65_536)
        .read_properties(false);

    let tagged_file = Probe::open(path)
        .ok()
        .and_then(|p| p.guess_file_type().ok())
        .and_then(|p| p.options(relaxed_opts).read().ok())
        .or_else(|| {
            Probe::open(path)
                .ok()
                .and_then(|p| p.guess_file_type().ok())
                .and_then(|p| p.options(tags_only_opts).read().ok())
        })
        .or_else(|| lofty::read_from_path(path).ok());

    let Some(tagged_file) = tagged_file else {
        return out;
    };

    let props = tagged_file.properties();
    out.duration_ms = props.duration().as_millis() as u64;
    if let Some(ch) = props.channels() {
        out.channels = u16::from(ch);
    }
    if let Some(sr) = props.sample_rate() {
        out.sample_rate_hz = sr;
    }
    if let Some(bd) = props.bit_depth() {
        out.bit_depth = u16::from(bd);
    }
    if let Some(kbps) = props.audio_bitrate().or_else(|| props.overall_bitrate()) {
        out.bitrate_bps = kbps.saturating_mul(1_000);
    } else if let Some(bps) = (file_size.saturating_mul(8_000)).checked_div(out.duration_ms) {
        out.bitrate_bps = bps as u32;
    }

    // Apply primary tag first, then fill any missing metadata fields from secondary tags
    // (e.g. WAV with cover-only ID3v2 + populated RIFF INFO, or MP3 with ID3v2 + ID3v1/APEv2).
    let primary = tagged_file.primary_tag();
    let mut filled = TagFieldTracker::default();
    if let Some(tag) = primary {
        apply_lofty_tag_tracked(&mut out, tag, &mut filled);
    }
    for tag in tagged_file.tags() {
        if primary.is_some_and(|p| std::ptr::eq(p, tag)) {
            continue;
        }
        apply_lofty_tag_tracked(&mut out, tag, &mut filled);
    }

    out
}

#[derive(Default)]
struct TagFieldTracker {
    title: bool,
    artist: bool,
    album: bool,
    album_artist: bool,
    genre: bool,
    cover: bool,
}

fn is_placeholder_title(raw: &str) -> bool {
    let cleaned = raw.trim_matches(|c: char| c.is_whitespace() || c == '\0');
    cleaned.is_empty()
        || matches!(cleaned, "未知歌曲" | "未知歌名" | "未知标题" | "未知曲目")
        || cleaned.eq_ignore_ascii_case("unknown")
        || cleaned.eq_ignore_ascii_case("unknown title")
}

fn extract_filename_stem(path: &Path) -> String {
    let base = path
        .file_name()
        .and_then(|s| s.to_str())
        .unwrap_or("Unknown");
    match base.rfind('.') {
        Some(dot) if dot > 0 => base[..dot].to_string(),
        _ => base.to_string(),
    }
}

fn apply_lofty_tag_tracked(
    out: &mut ExtractedAudioFile,
    tag: &lofty::tag::Tag,
    filled: &mut TagFieldTracker,
) {
    if !filled.title {
        if let Some(title) = tag.title() {
            let trimmed = title.trim_matches(|c: char| c.is_whitespace() || c == '\0');
            if !is_placeholder_title(trimmed) {
                out.title = trimmed.to_string();
                filled.title = true;
            }
        }
    }

    // Collect multi-value artists when present, fallback to composer when artist is absent
    if !filled.artist {
        let multi_artists: Vec<String> = tag
            .get_strings(&ItemKey::TrackArtist)
            .map(str::trim)
            .filter(|s| !s.is_empty())
            .map(ToString::to_string)
            .collect();

        if multi_artists.len() > 1 {
            out.artist_display = multi_artists.join(" / ");
            out.artists = multi_artists;
            filled.artist = true;
        } else if let Some(artist) = tag.artist() {
            let trimmed = artist.trim();
            if !trimmed.is_empty() {
                out.artist_display = trimmed.to_string();
                out.artists = split_artists(trimmed, &[]);
                filled.artist = true;
            }
        } else if let Some(composer) = tag.get_string(&ItemKey::Composer) {
            let trimmed = composer.trim();
            if !trimmed.is_empty() {
                out.artist_display = trimmed.to_string();
                out.artists = split_artists(trimmed, &[]);
                filled.artist = true;
            }
        }
    }

    if !filled.album {
        if let Some(album) = tag.album() {
            let trimmed = album.trim();
            if !trimmed.is_empty() {
                out.album_name = trimmed.to_string();
                filled.album = true;
            }
        }
    }

    if !filled.album_artist {
        if let Some(album_artist) = tag.get_string(&ItemKey::AlbumArtist) {
            let trimmed = album_artist.trim();
            if !trimmed.is_empty() {
                out.album_artist = trimmed.to_string();
                filled.album_artist = true;
            }
        } else if out.artist_display != "未知歌手" {
            out.album_artist = out.artist_display.clone();
        }
    }

    if !filled.genre {
        if let Some(genre) = tag.genre() {
            let trimmed = genre.trim();
            if !trimmed.is_empty() {
                out.genre = trimmed.to_string();
                filled.genre = true;
            }
        }
    }

    if out.track_number.is_none() {
        out.track_number = tag.track();
    }
    if out.disc_number.is_none() {
        out.disc_number = tag.disk();
    }
    if out.year.is_none() {
        out.year = tag.year().map(|y| y as i32);
    }
    if !out.has_embedded_lyrics {
        out.has_embedded_lyrics = tag.get_string(&ItemKey::Lyrics).is_some();
    }

    if !filled.cover {
        if let Some(pic) = tag.pictures().first() {
            if !pic.data().is_empty() {
                out.cover_bytes = Some(pic.data().to_vec());
                filled.cover = true;
            }
        }
    }
}

/// Parses `.dsf` (`DSD ` + `fmt ` + trailing ID3v2 at `metadata_offset`).
fn extract_dsf(
    path: &Path,
    file_name: String,
    file_size: u64,
    fingerprint: ContentFingerprint,
) -> Result<ExtractedAudioFile, MetadataError> {
    let mut file = File::open(path)?;
    let mut header = [0u8; 80];
    file.read_exact(&mut header).map_err(|_| {
        MetadataError::InvalidContainer("DSF file shorter than 80-byte header".into())
    })?;

    if &header[0..4] != b"DSD " || &header[28..32] != b"fmt " {
        return Err(MetadataError::InvalidContainer(
            "invalid DSF magic bytes (expected 'DSD ' + 'fmt ')".into(),
        ));
    }

    let metadata_offset = u64::from_le_bytes(header[20..28].try_into().unwrap());
    let channel_num = u32::from_le_bytes(header[52..56].try_into().unwrap());
    let sample_rate_hz = u32::from_le_bytes(header[56..60].try_into().unwrap());
    let sample_count = u64::from_le_bytes(header[64..72].try_into().unwrap());

    let mut out = default_extracted(file_name, file_size, fingerprint, AudioFormat::Dsf);
    out.codec = "dsd".to_string();
    out.channels = channel_num.clamp(1, 8) as u16;
    out.sample_rate_hz = if sample_rate_hz > 0 {
        sample_rate_hz
    } else {
        2_822_400
    };
    out.bit_depth = 1;
    out.bitrate_bps = out.sample_rate_hz.saturating_mul(u32::from(out.channels));
    if let Some(ms) = sample_count
        .saturating_mul(1_000)
        .checked_div(u64::from(out.sample_rate_hz))
    {
        out.duration_ms = ms;
    }

    // Parse trailing ID3v2 metadata chunk when present (fixes legacy Android DSD missing cover!)
    if metadata_offset >= 80
        && metadata_offset + 10 < file_size
        && file.seek(SeekFrom::Start(metadata_offset)).is_ok()
    {
        let mut id3_bytes = Vec::new();
        if file.read_to_end(&mut id3_bytes).is_ok() && id3_bytes.starts_with(b"ID3") {
            apply_raw_id3v2_bytes(&id3_bytes, &mut out);
        }
    }

    Ok(out)
}

/// Parses `.dff` (DSDIFF big-endian `FRM8` / `PROP` / `FS  ` / `CHNL` / `DSD ` / `DST `).
fn extract_dff(
    path: &Path,
    file_name: String,
    file_size: u64,
    fingerprint: ContentFingerprint,
) -> Result<ExtractedAudioFile, MetadataError> {
    let mut file = File::open(path)?;
    let mut magic = [0u8; 16];
    file.read_exact(&mut magic).map_err(|_| {
        MetadataError::InvalidContainer("DFF file shorter than 16-byte FRM8 header".into())
    })?;

    if &magic[0..4] != b"FRM8" || &magic[12..16] != b"DSD " {
        return Err(MetadataError::InvalidContainer(
            "invalid DFF magic bytes (expected 'FRM8' + 'DSD ')".into(),
        ));
    }

    let mut out = default_extracted(file_name, file_size, fingerprint, AudioFormat::Dff);
    out.codec = "dsd".to_string();
    out.sample_rate_hz = 2_822_400;
    out.bit_depth = 1;
    out.channels = 2;

    let mut dsd_data_bytes: u64 = 0;
    let mut pos: u64 = 16;

    while pos + 12 <= file_size {
        file.seek(SeekFrom::Start(pos))?;
        let mut chunk_hdr = [0u8; 12];
        if file.read_exact(&mut chunk_hdr).is_err() {
            break;
        }
        let chunk_id = &chunk_hdr[0..4];
        let chunk_size = u64::from_be_bytes(chunk_hdr[4..12].try_into().unwrap());
        let data_start = pos + 12;
        let next_pos = data_start.saturating_add(chunk_size + (chunk_size & 1));

        match chunk_id {
            b"PROP" => {
                // PROP starts with 4-byte property type ("SND "), followed by sub-chunks
                if chunk_size >= 4 {
                    let mut prop_type = [0u8; 4];
                    if file.read_exact(&mut prop_type).is_ok() && &prop_type == b"SND " {
                        parse_dff_prop_subchunks(
                            &mut file,
                            data_start + 4,
                            data_start.saturating_add(chunk_size).min(file_size),
                            &mut out,
                        )?;
                    }
                }
            }
            b"DSD " => {
                dsd_data_bytes = chunk_size;
            }
            b"DST " => {
                out.codec = "dst".to_string();
                out.is_dst_compressed = true;
            }
            b"DIIN" => {
                // Standard DSDIFF Edited Master Information (`DITI` title / `DIAR` artist)
                parse_dff_diin_subchunks(
                    &mut file,
                    data_start,
                    data_start.saturating_add(chunk_size).min(file_size),
                    &mut out,
                )?;
            }
            b"ID3 " => {
                let read_len = chunk_size.min(file_size.saturating_sub(data_start)) as usize;
                let mut id3_bytes = vec![0u8; read_len];
                if file.read_exact(&mut id3_bytes).is_ok() && id3_bytes.starts_with(b"ID3") {
                    apply_raw_id3v2_bytes(&id3_bytes, &mut out);
                }
            }
            _ => {}
        }

        if next_pos <= pos {
            break;
        }
        pos = next_pos;
    }

    out.bitrate_bps = out.sample_rate_hz.saturating_mul(u32::from(out.channels));
    if dsd_data_bytes > 0 {
        if let Some(ms) = dsd_data_bytes
            .saturating_mul(8)
            .checked_div(u64::from(out.channels))
            .and_then(|bits| {
                bits.saturating_mul(1_000)
                    .checked_div(u64::from(out.sample_rate_hz))
            })
        {
            out.duration_ms = ms;
        }
    }

    Ok(out)
}

fn apply_raw_id3v2_bytes(id3_bytes: &[u8], out: &mut ExtractedAudioFile) {
    let cursor = Cursor::new(id3_bytes);
    let opts = ParseOptions::new()
        .parsing_mode(ParsingMode::Relaxed)
        .read_properties(false);
    if let Ok(tagged) = Probe::with_file_type(cursor, FileType::Mpeg)
        .options(opts)
        .read()
    {
        let mut filled = TagFieldTracker::default();
        if let Some(tag) = tagged.primary_tag() {
            apply_lofty_tag_tracked(out, tag, &mut filled);
        }
        for tag in tagged.tags() {
            apply_lofty_tag_tracked(out, tag, &mut filled);
        }
    }
}

/// Parses DSDIFF 1.5 `DIIN` sub-chunks (`DITI` disc title, `DIAR` disc artist).
fn parse_dff_diin_subchunks(
    file: &mut File,
    mut pos: u64,
    end: u64,
    out: &mut ExtractedAudioFile,
) -> std::io::Result<()> {
    while pos + 12 <= end {
        file.seek(SeekFrom::Start(pos))?;
        let mut sub = [0u8; 12];
        if file.read_exact(&mut sub).is_err() {
            break;
        }
        let id = &sub[0..4];
        let size = u64::from_be_bytes(sub[4..12].try_into().unwrap());
        let data_start = pos + 12;
        let next = data_start.saturating_add(size + (size & 1));

        if (id == b"DITI" || id == b"DIAR") && size >= 4 {
            let mut len_buf = [0u8; 4];
            if file.read_exact(&mut len_buf).is_ok() {
                let text_len = u32::from_be_bytes(len_buf) as usize;
                let max_avail =
                    size.saturating_sub(4)
                        .min(end.saturating_sub(data_start + 4)) as usize;
                let clamped = text_len.min(max_avail);
                if clamped > 0 {
                    let mut text_buf = vec![0u8; clamped];
                    if file.read_exact(&mut text_buf).is_ok() {
                        let text = String::from_utf8_lossy(&text_buf).trim().to_string();
                        if !text.is_empty() {
                            if id == b"DITI" && out.title == out.file_name {
                                out.title = text;
                            } else if id == b"DIAR" && out.artist_display == "未知歌手" {
                                out.artist_display = text.clone();
                                out.artists = split_artists(&text, &[]);
                            }
                        }
                    }
                }
            }
        }

        if next <= pos {
            break;
        }
        pos = next;
    }
    Ok(())
}

fn parse_dff_prop_subchunks(
    file: &mut File,
    mut pos: u64,
    end: u64,
    out: &mut ExtractedAudioFile,
) -> std::io::Result<()> {
    while pos + 12 <= end {
        file.seek(SeekFrom::Start(pos))?;
        let mut sub = [0u8; 12];
        if file.read_exact(&mut sub).is_err() {
            break;
        }
        let id = &sub[0..4];
        let size = u64::from_be_bytes(sub[4..12].try_into().unwrap());
        let data_start = pos + 12;
        let next = data_start.saturating_add(size + (size & 1));

        match id {
            b"FS  " if size >= 4 => {
                let mut buf = [0u8; 4];
                if file.read_exact(&mut buf).is_ok() {
                    let sr = u32::from_be_bytes(buf);
                    if sr > 0 {
                        out.sample_rate_hz = sr;
                    }
                }
            }
            b"CHNL" if size >= 2 => {
                let mut buf = [0u8; 2];
                if file.read_exact(&mut buf).is_ok() {
                    let ch = u16::from_be_bytes(buf);
                    if ch > 0 {
                        out.channels = ch;
                    }
                }
            }
            b"CMPR" if size >= 4 => {
                let mut buf = [0u8; 4];
                if file.read_exact(&mut buf).is_ok() && &buf == b"DST " {
                    out.codec = "dst".to_string();
                    out.is_dst_compressed = true;
                }
            }
            _ => {}
        }

        if next <= pos {
            break;
        }
        pos = next;
    }
    Ok(())
}

fn find_sidecar_cover(audio_path: &Path) -> Option<Vec<u8>> {
    let parent = audio_path.parent()?;
    for candidate in SIDECAR_COVER_NAMES {
        let p = parent.join(candidate);
        if p.is_file() {
            if let Ok(bytes) = std::fs::read(&p) {
                if !bytes.is_empty() {
                    return Some(bytes);
                }
            }
        }
    }
    None
}

fn default_extracted(
    file_name: String,
    file_size: u64,
    fingerprint: ContentFingerprint,
    format: AudioFormat,
) -> ExtractedAudioFile {
    ExtractedAudioFile {
        title: file_name.clone(),
        file_name,
        file_size,
        fingerprint,
        format,
        codec: format.as_str().to_string(),
        channels: 2,
        sample_rate_hz: 44_100,
        bit_depth: if format.is_dsd() { 1 } else { 16 },
        bitrate_bps: 0,
        duration_ms: 0,
        artist_display: "未知歌手".to_string(),
        artists: vec!["未知歌手".to_string()],
        album_name: "未知专辑".to_string(),
        album_artist: "未知专辑作家".to_string(),
        genre: "未知流派".to_string(),
        track_number: None,
        disc_number: None,
        year: None,
        cover_bytes: None,
        has_embedded_lyrics: false,
        is_dst_compressed: false,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn build_minimal_wav(
        sample_rate: u32,
        channels: u16,
        bits: u16,
        duration_secs: u32,
    ) -> Vec<u8> {
        let byte_rate = sample_rate * u32::from(channels) * u32::from(bits / 8);
        let block_align = channels * (bits / 8);
        let data_size = byte_rate * duration_secs;
        let mut buf = Vec::with_capacity(44 + data_size as usize);
        buf.extend_from_slice(b"RIFF");
        buf.extend_from_slice(&(36 + data_size).to_le_bytes());
        buf.extend_from_slice(b"WAVE");
        buf.extend_from_slice(b"fmt ");
        buf.extend_from_slice(&16u32.to_le_bytes());
        buf.extend_from_slice(&1u16.to_le_bytes()); // PCM
        buf.extend_from_slice(&channels.to_le_bytes());
        buf.extend_from_slice(&sample_rate.to_le_bytes());
        buf.extend_from_slice(&byte_rate.to_le_bytes());
        buf.extend_from_slice(&block_align.to_le_bytes());
        buf.extend_from_slice(&bits.to_le_bytes());
        buf.extend_from_slice(b"data");
        buf.extend_from_slice(&data_size.to_le_bytes());
        buf.resize(44 + data_size as usize, 0);
        buf
    }

    fn build_id3v23_tit2_frame(title: &str) -> Vec<u8> {
        let text = title.as_bytes();
        let frame_size = (1 + text.len()) as u32;
        let mut frame = Vec::new();
        frame.extend_from_slice(b"TIT2");
        frame.extend_from_slice(&frame_size.to_be_bytes());
        frame.extend_from_slice(&[0x00, 0x00]); // flags
        frame.push(0x03); // UTF-8
        frame.extend_from_slice(text);

        let tag_size = frame.len() as u32;
        let synchsafe = [
            ((tag_size >> 21) & 0x7F) as u8,
            ((tag_size >> 14) & 0x7F) as u8,
            ((tag_size >> 7) & 0x7F) as u8,
            (tag_size & 0x7F) as u8,
        ];
        let mut id3 = Vec::new();
        id3.extend_from_slice(b"ID3");
        id3.extend_from_slice(&[0x03, 0x00, 0x00]); // v2.3.0
        id3.extend_from_slice(&synchsafe);
        id3.extend_from_slice(&frame);
        id3
    }

    fn build_minimal_dsf_with_trailing_id3(
        sample_rate: u32,
        sample_count: u64,
        title: &str,
    ) -> Vec<u8> {
        let id3 = build_id3v23_tit2_frame(title);
        let data_chunk_size: u64 = 12 + 16; // header + 16 bytes dummy DSD payload
        let metadata_offset: u64 = 28 + 52 + data_chunk_size;
        let total_size = metadata_offset + id3.len() as u64;

        let mut buf = Vec::with_capacity(total_size as usize);
        // DSD chunk (28 bytes)
        buf.extend_from_slice(b"DSD ");
        buf.extend_from_slice(&28u64.to_le_bytes());
        buf.extend_from_slice(&total_size.to_le_bytes());
        buf.extend_from_slice(&metadata_offset.to_le_bytes());
        // fmt chunk (52 bytes)
        buf.extend_from_slice(b"fmt ");
        buf.extend_from_slice(&52u64.to_le_bytes());
        buf.extend_from_slice(&1u32.to_le_bytes()); // version
        buf.extend_from_slice(&0u32.to_le_bytes()); // format id (DSD raw)
        buf.extend_from_slice(&2u32.to_le_bytes()); // stereo channel type
        buf.extend_from_slice(&2u32.to_le_bytes()); // 2 channels
        buf.extend_from_slice(&sample_rate.to_le_bytes());
        buf.extend_from_slice(&1u32.to_le_bytes()); // 1-bit LSB
        buf.extend_from_slice(&sample_count.to_le_bytes());
        buf.extend_from_slice(&4096u32.to_le_bytes()); // block size
        buf.extend_from_slice(&0u32.to_le_bytes()); // reserved
                                                    // data chunk
        buf.extend_from_slice(b"data");
        buf.extend_from_slice(&data_chunk_size.to_le_bytes());
        buf.extend_from_slice(&[0x69u8; 16]);
        // trailing ID3v2
        buf.extend_from_slice(&id3);
        buf
    }

    fn build_minimal_dff(sample_rate: u32, channels: u16, dsd_bytes: usize) -> Vec<u8> {
        let mut prop_body = Vec::new();
        prop_body.extend_from_slice(b"SND ");
        // FS chunk
        prop_body.extend_from_slice(b"FS  ");
        prop_body.extend_from_slice(&4u64.to_be_bytes());
        prop_body.extend_from_slice(&sample_rate.to_be_bytes());
        // CHNL chunk
        prop_body.extend_from_slice(b"CHNL");
        prop_body.extend_from_slice(&((2 + channels * 4) as u64).to_be_bytes());
        prop_body.extend_from_slice(&channels.to_be_bytes());
        for _ in 0..channels {
            prop_body.extend_from_slice(b"SLFT");
        }

        let mut frm8_body = Vec::new();
        frm8_body.extend_from_slice(b"DSD ");
        frm8_body.extend_from_slice(b"PROP");
        frm8_body.extend_from_slice(&(prop_body.len() as u64).to_be_bytes());
        frm8_body.extend_from_slice(&prop_body);
        frm8_body.extend_from_slice(b"DSD ");
        frm8_body.extend_from_slice(&(dsd_bytes as u64).to_be_bytes());
        frm8_body.resize(frm8_body.len() + dsd_bytes, 0x69);

        let mut out = Vec::new();
        out.extend_from_slice(b"FRM8");
        out.extend_from_slice(&(frm8_body.len() as u64).to_be_bytes());
        out.extend_from_slice(&frm8_body);
        out
    }

    #[test]
    fn extracts_wav_dsf_trailing_id3_and_dff_metadata_accurately() {
        let dir = std::env::temp_dir().join(format!("windchime_meta_ext_{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();

        let wav_path = dir.join("hi_res.wav");
        std::fs::write(&wav_path, build_minimal_wav(96_000, 2, 24, 1)).unwrap();
        let wav = extract_audio_metadata(&wav_path).unwrap();
        assert_eq!(wav.format, AudioFormat::Wav);
        assert_eq!(wav.sample_rate_hz, 96_000);
        assert_eq!(wav.bit_depth, 24);
        assert_eq!(wav.duration_ms, 1_000);

        let dsf_path = dir.join("sacd_track.dsf");
        std::fs::write(
            &dsf_path,
            build_minimal_dsf_with_trailing_id3(2_822_400, 2_822_400 * 3, "WindChime SACD"),
        )
        .unwrap();
        let dsf = extract_audio_metadata(&dsf_path).unwrap();
        assert_eq!(dsf.format, AudioFormat::Dsf);
        assert_eq!(dsf.sample_rate_hz, 2_822_400);
        assert_eq!(dsf.bit_depth, 1);
        assert_eq!(dsf.duration_ms, 3_000);
        assert_eq!(dsf.title, "WindChime SACD");

        let dff_path = dir.join("dsd128.dff");
        // 1 second of 2-ch DSD64 = 2_822_400 * 2 / 8 = 705_600 bytes; test 100ms = 70_560 bytes
        std::fs::write(&dff_path, build_minimal_dff(2_822_400, 2, 70_560)).unwrap();
        let dff = extract_audio_metadata(&dff_path).unwrap();
        assert_eq!(dff.format, AudioFormat::Dff);
        assert_eq!(dff.sample_rate_hz, 2_822_400);
        assert_eq!(dff.channels, 2);
        assert_eq!(dff.duration_ms, 100);
        assert!(!dff.is_dst_compressed);

        // Also verify DSDIFF `DIIN` -> `DITI` / `DIAR` metadata parsing
        let mut dff_with_diin = build_minimal_dff(2_822_400, 2, 70_560);
        let title_bytes = b"Sakura DSD";
        let artist_bytes = b"Nekofox";
        let mut diin_body = Vec::new();
        // DITI chunk
        diin_body.extend_from_slice(b"DITI");
        let diti_size = (4 + title_bytes.len()) as u64;
        diin_body.extend_from_slice(&diti_size.to_be_bytes());
        diin_body.extend_from_slice(&(title_bytes.len() as u32).to_be_bytes());
        diin_body.extend_from_slice(title_bytes);
        if diti_size & 1 == 1 {
            diin_body.push(0);
        }
        // DIAR chunk
        diin_body.extend_from_slice(b"DIAR");
        let diar_size = (4 + artist_bytes.len()) as u64;
        diin_body.extend_from_slice(&diar_size.to_be_bytes());
        diin_body.extend_from_slice(&(artist_bytes.len() as u32).to_be_bytes());
        diin_body.extend_from_slice(artist_bytes);
        if diar_size & 1 == 1 {
            diin_body.push(0);
        }
        dff_with_diin.extend_from_slice(b"DIIN");
        dff_with_diin.extend_from_slice(&(diin_body.len() as u64).to_be_bytes());
        dff_with_diin.extend_from_slice(&diin_body);
        let new_frm8_len = (dff_with_diin.len() - 12) as u64;
        dff_with_diin[4..12].copy_from_slice(&new_frm8_len.to_be_bytes());

        let dff_diin_path = dir.join("diin_meta.dff");
        std::fs::write(&dff_diin_path, dff_with_diin).unwrap();
        let dff_diin = extract_audio_metadata(&dff_diin_path).unwrap();
        assert_eq!(dff_diin.title, "Sakura DSD");
        assert_eq!(dff_diin.artist_display, "Nekofox");

        let _ = std::fs::remove_dir_all(&dir);
    }
}
