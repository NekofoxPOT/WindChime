//! Embedded & sidecar `.lrc` lyrics extraction and parsing for WindChime (铃音).
//!
//! Resolution strategy:
//! - `LyricsSourcePriority::EmbeddedFirst`: embedded audio tags -> same-directory `<stem>.lrc` -> `None`.
//! - `LyricsSourcePriority::LrcFirst`: same-directory `<stem>.lrc` -> embedded audio tags -> `None`.
//!
//! Supports:
//! - Embedded tags across FLAC/Vorbis (`LYRICS` / `UNSYNCEDLYRICS`), ID3v2 (`USLT` / `SYLT`),
//!   MP4/M4A (`©lyr`), APE, WAV, AIFF, and `.dsf` trailing ID3v2 chunks.
//! - Sidecar `.lrc` files with automatic UTF-8 (BOM), UTF-16 LE/BE, GB18030, and Shift-JIS decoding.
//! - Standard LRC (`[mm:ss.xx]`, `[mm:ss.xxx]`, `[mm:ss:xx]`, `[mm:ss]`), multi-timestamp chorus lines,
//!   `[offset:±ms]`, enhanced word-timestamp stripping (`<mm:ss.xx>`), bilingual same-timestamp
//!   translation merging, and plain unsynced lyrics fallback.

use std::fs::File;
use std::io::{Cursor, Read, Seek, SeekFrom};
use std::path::{Path, PathBuf};

use encoding_rs::{GB18030, SHIFT_JIS, UTF_16BE, UTF_16LE};
use lofty::config::{ParseOptions, ParsingMode};
use lofty::file::{FileType, TaggedFileExt};
use lofty::prelude::ItemKey;
use lofty::probe::Probe;
use lofty::tag::ItemValue;

use crate::AudioFormat;

/// Maximum sidecar `.lrc` file size accepted (2 MiB safety guard against malformed files).
const MAX_LRC_FILE_BYTES: u64 = 2 * 1024 * 1024;

/// User-selectable lyric source resolution priority.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum LyricsSourcePriority {
    EmbeddedFirst,
    LrcFirst,
}

/// Effective lyric source resolved for a track.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum LyricsSourceKind {
    None,
    Embedded,
    LrcFile,
}

/// One parsed lyric row (synced timestamped line or plain unsynced line).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct LyricLine {
    /// Start timestamp in milliseconds when synced; `None` for plain unsynced lyrics.
    pub time_ms: Option<u64>,
    /// Primary lyric text.
    pub text: String,
    /// Optional secondary/translation text sharing the same timestamp.
    pub translation: Option<String>,
}

/// Complete resolved lyrics payload for a single track.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ResolvedTrackLyrics {
    pub active_source: LyricsSourceKind,
    pub has_embedded: bool,
    pub has_lrc_file: bool,
    pub is_synced: bool,
    pub lines: Vec<LyricLine>,
}

impl ResolvedTrackLyrics {
    pub fn empty() -> Self {
        Self {
            active_source: LyricsSourceKind::None,
            has_embedded: false,
            has_lrc_file: false,
            is_synced: false,
            lines: Vec::new(),
        }
    }
}

/// Resolves embedded and sidecar `.lrc` lyrics for `audio_path` according to `priority`.
///
/// Always reports both `has_embedded` and `has_lrc_file` so the UI knows whether toggling
/// priority can switch sources, while parsing whichever source wins (falling back to the
/// alternate source when the preferred source is absent).
pub fn resolve_track_lyrics(
    audio_path: &Path,
    priority: LyricsSourcePriority,
) -> ResolvedTrackLyrics {
    let embedded_raw = extract_embedded_lyrics(audio_path);
    let lrc_raw = load_sidecar_lrc(audio_path);

    let embedded_parsed = embedded_raw
        .as_deref()
        .map(parse_lyrics_text)
        .filter(|(_, lines)| !lines.is_empty());
    let lrc_parsed = lrc_raw
        .as_deref()
        .map(parse_lyrics_text)
        .filter(|(_, lines)| !lines.is_empty());

    let has_embedded = embedded_parsed.is_some();
    let has_lrc_file = lrc_parsed.is_some();

    let chosen = match priority {
        LyricsSourcePriority::EmbeddedFirst => embedded_parsed
            .map(|p| (LyricsSourceKind::Embedded, p))
            .or_else(|| lrc_parsed.map(|p| (LyricsSourceKind::LrcFile, p))),
        LyricsSourcePriority::LrcFirst => lrc_parsed
            .map(|p| (LyricsSourceKind::LrcFile, p))
            .or_else(|| embedded_parsed.map(|p| (LyricsSourceKind::Embedded, p))),
    };

    match chosen {
        Some((source, (is_synced, lines))) => ResolvedTrackLyrics {
            active_source: source,
            has_embedded,
            has_lrc_file,
            is_synced,
            lines,
        },
        None => ResolvedTrackLyrics {
            active_source: LyricsSourceKind::None,
            has_embedded,
            has_lrc_file,
            is_synced: false,
            lines: Vec::new(),
        },
    }
}

/// Extracts raw embedded lyrics text from an audio file (tags-only read, fast `<2ms`).
pub fn extract_embedded_lyrics(audio_path: &Path) -> Option<String> {
    if !audio_path.is_file() {
        return None;
    }

    let ext = audio_path
        .extension()
        .and_then(|e| e.to_str())
        .unwrap_or_default();
    let format = AudioFormat::from_extension(ext);

    if format == AudioFormat::Dsf {
        return extract_dsf_embedded_lyrics(audio_path);
    }

    let opts = ParseOptions::new()
        .parsing_mode(ParsingMode::Relaxed)
        .max_junk_bytes(65_536)
        .read_properties(false);

    let tagged = Probe::open(audio_path)
        .ok()
        .and_then(|p| p.guess_file_type().ok())
        .and_then(|p| p.options(opts).read().ok())
        .or_else(|| {
            Probe::open(audio_path)
                .ok()
                .and_then(|p| p.options(opts).read().ok())
        })?;

    extract_lyrics_from_tagged_file(&tagged)
}

fn extract_dsf_embedded_lyrics(path: &Path) -> Option<String> {
    let mut file = File::open(path).ok()?;
    let file_size = file.metadata().ok()?.len();
    let mut header = [0u8; 80];
    file.read_exact(&mut header).ok()?;
    if &header[0..4] != b"DSD " || &header[28..32] != b"fmt " {
        return None;
    }
    let metadata_offset = u64::from_le_bytes(header[20..28].try_into().ok()?);
    if metadata_offset < 80 || metadata_offset + 10 >= file_size {
        return None;
    }
    file.seek(SeekFrom::Start(metadata_offset)).ok()?;
    let mut id3_bytes = Vec::new();
    file.read_to_end(&mut id3_bytes).ok()?;
    if !id3_bytes.starts_with(b"ID3") {
        return None;
    }
    let cursor = Cursor::new(id3_bytes);
    let opts = ParseOptions::new()
        .parsing_mode(ParsingMode::Relaxed)
        .read_properties(false);
    let tagged = Probe::with_file_type(cursor, FileType::Mpeg)
        .options(opts)
        .read()
        .ok()?;
    extract_lyrics_from_tagged_file(&tagged)
}

fn extract_lyrics_from_tagged_file(tagged: &lofty::file::TaggedFile) -> Option<String> {
    let mut best_unsynced: Option<String> = None;

    let mut inspect_tag = |tag: &lofty::tag::Tag| -> Option<String> {
        // 1. Standard `ItemKey::Lyrics` (ID3v2 USLT, Vorbis LYRICS, MP4 ©lyr, APE Lyrics)
        for text in tag.get_strings(&ItemKey::Lyrics) {
            let trimmed = text.trim();
            if trimmed.is_empty() {
                continue;
            }
            if looks_timestamped(trimmed) {
                return Some(trimmed.to_string());
            }
            if best_unsynced.is_none() {
                best_unsynced = Some(trimmed.to_string());
            }
        }

        // 2. Vendor/custom lyric tag keys (e.g. Vorbis `UNSYNCEDLYRICS`, `SYNCEDLYRICS`, `LYRIC`,
        //    ID3v2 `SYLT` binary frames, Windows Media `WM/Lyrics`).
        for item in tag.items() {
            let key_is_lyric = match item.key() {
                ItemKey::Lyrics => true,
                ItemKey::Unknown(name) => is_lyric_tag_key(name),
                _ => false,
            };
            if !key_is_lyric {
                continue;
            }
            match item.value() {
                ItemValue::Text(t) | ItemValue::Locator(t) => {
                    let trimmed = t.trim();
                    if trimmed.is_empty() {
                        continue;
                    }
                    if looks_timestamped(trimmed) {
                        return Some(trimmed.to_string());
                    }
                    if best_unsynced.is_none() {
                        best_unsynced = Some(trimmed.to_string());
                    }
                }
                ItemValue::Binary(bytes) => {
                    if let ItemKey::Unknown(name) = item.key() {
                        if name.eq_ignore_ascii_case("SYLT") {
                            if let Some(lrc) = decode_id3v2_sylt_frame(bytes) {
                                return Some(lrc);
                            }
                        }
                    }
                }
            }
        }
        None
    };

    if let Some(primary) = tagged.primary_tag() {
        if let Some(synced) = inspect_tag(primary) {
            return Some(synced);
        }
    }
    for tag in tagged.tags() {
        if tagged.primary_tag().is_some_and(|p| std::ptr::eq(p, tag)) {
            continue;
        }
        if let Some(synced) = inspect_tag(tag) {
            return Some(synced);
        }
    }

    best_unsynced
}

fn is_lyric_tag_key(raw: &str) -> bool {
    let upper = raw.trim().to_ascii_uppercase();
    matches!(
        upper.as_str(),
        "LYRICS"
            | "LYRIC"
            | "UNSYNCEDLYRICS"
            | "UNSYNCED LYRICS"
            | "SYNCEDLYRICS"
            | "SYNCED LYRICS"
            | "USLT"
            | "SYLT"
            | "WM/LYRICS"
            | "WM/LYRICS_SYNCHRONISED"
            | "©LYR"
    )
}

/// Decodes an ID3v2 `SYLT` (Synchronized Lyrics) binary payload into standard LRC text.
fn decode_id3v2_sylt_frame(bytes: &[u8]) -> Option<String> {
    // Format: [encoding:1][lang:3][timestamp_fmt:1][content_type:1][desc...NUL][entries...]
    if bytes.len() < 7 {
        return None;
    }
    let encoding = bytes[0];
    let timestamp_fmt = bytes[4];
    // timestamp_fmt == 2 means milliseconds; == 1 means MPEG frames (cannot convert without frame rate)
    if timestamp_fmt != 2 {
        return None;
    }
    let wide = encoding == 1 || encoding == 2;
    let mut pos = 6usize;

    // Skip content descriptor terminated by 1-byte or 2-byte NUL
    pos = skip_id3_cstring(bytes, pos, wide)?;

    let mut out = String::new();
    while pos < bytes.len() {
        let text_start = pos;
        let next_pos = skip_id3_cstring(bytes, pos, wide)?;
        if next_pos + 4 > bytes.len() {
            break;
        }
        let nul_len = if wide { 2 } else { 1 };
        let text_bytes = &bytes[text_start..next_pos.saturating_sub(nul_len)];
        let ts_ms = u32::from_be_bytes([
            bytes[next_pos],
            bytes[next_pos + 1],
            bytes[next_pos + 2],
            bytes[next_pos + 3],
        ]);
        pos = next_pos + 4;

        let text = decode_id3_text_bytes(text_bytes, encoding);
        let cleaned = text.trim();
        if !cleaned.is_empty() {
            let mins = ts_ms / 60_000;
            let secs = (ts_ms % 60_000) / 1_000;
            let ms = ts_ms % 1_000;
            use std::fmt::Write;
            let _ = writeln!(&mut out, "[{mins:02}:{secs:02}.{ms:03}]{cleaned}");
        }
    }

    if out.is_empty() {
        None
    } else {
        Some(out)
    }
}

fn skip_id3_cstring(bytes: &[u8], start: usize, wide: bool) -> Option<usize> {
    if wide {
        let mut i = start;
        while i + 1 < bytes.len() {
            if bytes[i] == 0 && bytes[i + 1] == 0 {
                return Some(i + 2);
            }
            i += 2;
        }
        None
    } else {
        let rel = bytes[start..].iter().position(|&b| b == 0)?;
        Some(start + rel + 1)
    }
}

fn decode_id3_text_bytes(bytes: &[u8], encoding: u8) -> String {
    match encoding {
        0 => bytes.iter().map(|&b| b as char).collect(),
        1 => {
            if bytes.starts_with(&[0xFE, 0xFF]) {
                UTF_16BE.decode(&bytes[2..]).0.into_owned()
            } else if bytes.starts_with(&[0xFF, 0xFE]) {
                UTF_16LE.decode(&bytes[2..]).0.into_owned()
            } else {
                UTF_16LE.decode(bytes).0.into_owned()
            }
        }
        2 => UTF_16BE.decode(bytes).0.into_owned(),
        _ => String::from_utf8_lossy(bytes).into_owned(),
    }
}

/// Finds and decodes a same-directory sidecar `.lrc` file matching the audio track's stem.
pub fn load_sidecar_lrc(audio_path: &Path) -> Option<String> {
    let lrc_path = find_sidecar_lrc_path(audio_path)?;
    let meta = std::fs::metadata(&lrc_path).ok()?;
    if meta.len() == 0 || meta.len() > MAX_LRC_FILE_BYTES {
        return None;
    }
    let raw_bytes = std::fs::read(&lrc_path).ok()?;
    let decoded = decode_lyrics_bytes(&raw_bytes);
    if decoded.trim().is_empty() {
        None
    } else {
        Some(decoded)
    }
}

fn find_sidecar_lrc_path(audio_path: &Path) -> Option<PathBuf> {
    let parent = audio_path.parent()?;
    let stem = audio_path.file_stem()?.to_str()?;
    if stem.is_empty() {
        return None;
    }

    // Fast path: exact `.lrc` / `.LRC` sibling
    for ext in ["lrc", "LRC", "Lrc"] {
        let candidate = parent.join(format!("{stem}.{ext}"));
        if candidate.is_file() {
            return Some(candidate);
        }
    }

    // Case-insensitive directory fallback (covers Android FUSE/ext4 mixed-case filenames)
    let read_dir = std::fs::read_dir(parent).ok()?;
    for entry in read_dir.flatten() {
        let p = entry.path();
        if !p.is_file() {
            continue;
        }
        let Some(entry_ext) = p.extension().and_then(|e| e.to_str()) else {
            continue;
        };
        if !entry_ext.eq_ignore_ascii_case("lrc") {
            continue;
        }
        if let Some(entry_stem) = p.file_stem().and_then(|s| s.to_str()) {
            if entry_stem.eq_ignore_ascii_case(stem) {
                return Some(p);
            }
        }
    }

    None
}

/// Decodes raw `.lrc` bytes supporting UTF-8 (with/without BOM), UTF-16 LE/BE, GB18030, and Shift-JIS.
pub fn decode_lyrics_bytes(bytes: &[u8]) -> String {
    if bytes.starts_with(&[0xEF, 0xBB, 0xBF]) {
        return String::from_utf8_lossy(&bytes[3..]).into_owned();
    }
    if bytes.starts_with(&[0xFF, 0xFE]) {
        return UTF_16LE.decode(&bytes[2..]).0.into_owned();
    }
    if bytes.starts_with(&[0xFE, 0xFF]) {
        return UTF_16BE.decode(&bytes[2..]).0.into_owned();
    }
    if let Ok(utf8) = std::str::from_utf8(bytes) {
        return utf8.to_string();
    }

    // Compare GB18030 vs Shift-JIS by replacement-character error count and Hiragana/Katakana presence.
    let (gb_text, _, gb_had_errors) = GB18030.decode(bytes);
    let (sjis_text, _, sjis_had_errors) = SHIFT_JIS.decode(bytes);

    if !sjis_had_errors && gb_had_errors {
        return sjis_text.into_owned();
    }
    if !gb_had_errors && sjis_had_errors {
        return gb_text.into_owned();
    }

    let gb_rep = gb_text.chars().filter(|&c| c == '\u{FFFD}').count();
    let sjis_rep = sjis_text.chars().filter(|&c| c == '\u{FFFD}').count();
    if sjis_rep < gb_rep {
        return sjis_text.into_owned();
    }
    if gb_rep < sjis_rep {
        return gb_text.into_owned();
    }

    let sjis_kana = sjis_text
        .chars()
        .filter(|&c| ('\u{3040}'..='\u{30FF}').contains(&c))
        .count();
    let gb_kana = gb_text
        .chars()
        .filter(|&c| ('\u{3040}'..='\u{30FF}').contains(&c))
        .count();
    if sjis_kana > gb_kana.saturating_mul(2) && sjis_kana >= 4 {
        sjis_text.into_owned()
    } else {
        gb_text.into_owned()
    }
}

fn looks_timestamped(raw: &str) -> bool {
    raw.lines().take(40).any(|line| {
        parse_leading_timestamps(line.trim_start_matches('\u{FEFF}').trim())
            .0
            .is_empty()
            .not()
    })
}

trait BoolExt {
    fn not(self) -> bool;
}
impl BoolExt for bool {
    fn not(self) -> bool {
        !self
    }
}

/// Parses raw LRC or plain unsynced lyrics text into `(is_synced, lines)`.
pub fn parse_lyrics_text(raw: &str) -> (bool, Vec<LyricLine>) {
    let cleaned = raw.trim_start_matches('\u{FEFF}');
    let normalized = cleaned.replace("\r\n", "\n").replace('\r', "\n");

    let mut offset_ms: i64 = 0;
    let mut synced_entries: Vec<(u64, usize, String)> = Vec::new();

    for (line_order, raw_line) in normalized.lines().enumerate() {
        let trimmed = raw_line.trim_start_matches('\u{FEFF}').trim();
        if trimmed.is_empty() {
            continue;
        }
        if let Some(parsed_offset) = parse_offset_tag(trimmed) {
            offset_ms = parsed_offset;
            continue;
        }
        if is_lrc_metadata_line(trimmed) {
            continue;
        }

        let (timestamps, remainder) = parse_leading_timestamps(trimmed);
        if timestamps.is_empty() {
            continue;
        }

        let text = strip_enhanced_word_timestamps(remainder).trim().to_string();
        if text.is_empty() {
            continue;
        }

        for ts in timestamps {
            synced_entries.push((ts, line_order, text.clone()));
        }
    }

    if !synced_entries.is_empty() {
        // Apply LRC `[offset:±ms]` per standard spec: positive offset shifts lyrics earlier.
        for entry in &mut synced_entries {
            let shifted = (entry.0 as i64).saturating_sub(offset_ms).max(0) as u64;
            entry.0 = shifted;
        }

        synced_entries.sort_by_key(|(ts, order, _)| (*ts, *order));

        let mut merged: Vec<LyricLine> = Vec::with_capacity(synced_entries.len());
        for (ts, _, text) in synced_entries {
            if let Some(last) = merged.last_mut() {
                if last.time_ms == Some(ts) {
                    if last.text == text {
                        continue;
                    }
                    match &mut last.translation {
                        None => last.translation = Some(text),
                        Some(existing) if existing != &text => {
                            existing.push('\n');
                            existing.push_str(&text);
                        }
                        Some(_) => {}
                    }
                    continue;
                }
            }
            merged.push(LyricLine {
                time_ms: Some(ts),
                text,
                translation: None,
            });
        }
        return (true, merged);
    }

    // Plain unsynced lyrics fallback
    let mut plain_lines: Vec<LyricLine> = Vec::new();
    for raw_line in normalized.lines() {
        let trimmed = raw_line.trim_start_matches('\u{FEFF}').trim();
        if trimmed.is_empty()
            || is_lrc_metadata_line(trimmed)
            || parse_offset_tag(trimmed).is_some()
        {
            continue;
        }
        let cleaned_text = strip_enhanced_word_timestamps(trimmed).trim().to_string();
        if !cleaned_text.is_empty() {
            plain_lines.push(LyricLine {
                time_ms: None,
                text: cleaned_text,
                translation: None,
            });
        }
    }
    (false, plain_lines)
}

fn parse_offset_tag(line: &str) -> Option<i64> {
    if !line.starts_with('[') || !line.ends_with(']') {
        return None;
    }
    let inner = &line[1..line.len() - 1];
    let (key, val) = inner.split_once(':')?;
    if key.trim().eq_ignore_ascii_case("offset") {
        val.trim().parse::<i64>().ok()
    } else {
        None
    }
}

fn is_lrc_metadata_line(line: &str) -> bool {
    if !line.starts_with('[') || !line.ends_with(']') {
        return false;
    }
    let inner = &line[1..line.len() - 1];
    let Some((key, _)) = inner.split_once(':') else {
        return false;
    };
    let k = key.trim().to_ascii_lowercase();
    matches!(
        k.as_str(),
        "ti" | "ar"
            | "al"
            | "au"
            | "by"
            | "length"
            | "re"
            | "ve"
            | "tool"
            | "id"
            | "hash"
            | "sign"
            | "qq"
            | "total"
            | "la"
            | "language"
    )
}

/// Parses one or more leading `[mm:ss.xx]` / `[mm:ss.xxx]` / `[mm:ss:xx]` / `[mm:ss]` tags.
fn parse_leading_timestamps(mut s: &str) -> (Vec<u64>, &str) {
    let mut out = Vec::new();
    loop {
        let trimmed = s.trim_start();
        if !trimmed.starts_with('[') {
            break;
        }
        let Some(close) = trimmed.find(']') else {
            break;
        };
        let inside = &trimmed[1..close];
        let Some(ms) = parse_single_timestamp(inside) else {
            break;
        };
        out.push(ms);
        s = &trimmed[close + 1..];
    }
    (out, s)
}

fn parse_single_timestamp(raw: &str) -> Option<u64> {
    let s = raw.trim();
    let (min_part, rest) = s.split_once(':')?;
    if min_part.is_empty() || !min_part.bytes().all(|b| b.is_ascii_digit()) {
        return None;
    }
    let minutes: u64 = min_part.parse().ok()?;

    let (sec_part, frac_part) = if let Some((sec, frac)) = rest.split_once('.') {
        (sec, Some(frac))
    } else if let Some((sec, frac)) = rest.split_once(':') {
        (sec, Some(frac))
    } else {
        (rest, None)
    };

    if sec_part.is_empty() || sec_part.len() > 2 || !sec_part.bytes().all(|b| b.is_ascii_digit()) {
        return None;
    }
    let seconds: u64 = sec_part.parse().ok()?;
    if seconds >= 60 {
        return None;
    }

    let millis: u64 = match frac_part {
        None => 0,
        Some(f) if !f.is_empty() && f.bytes().all(|b| b.is_ascii_digit()) => match f.len() {
            1 => f.parse::<u64>().ok()? * 100,
            2 => f.parse::<u64>().ok()? * 10,
            3 => f.parse::<u64>().ok()?,
            _ => f[..3].parse::<u64>().ok()?,
        },
        _ => return None,
    };

    Some(minutes * 60_000 + seconds * 1_000 + millis)
}

/// Strips inline enhanced word-level timestamps like `<00:12.34>` while leaving regular text intact.
fn strip_enhanced_word_timestamps(input: &str) -> String {
    if !input.contains('<') {
        return input.to_string();
    }
    let mut out = String::with_capacity(input.len());
    let mut rest = input;
    while let Some(open) = rest.find('<') {
        out.push_str(&rest[..open]);
        let after_open = &rest[open + 1..];
        if let Some(close) = after_open.find('>') {
            let candidate = &after_open[..close];
            if parse_single_timestamp(candidate).is_some() {
                rest = &after_open[close + 1..];
                continue;
            }
        }
        out.push('<');
        rest = after_open;
    }
    out.push_str(rest);
    out
}

#[cfg(test)]
mod tests {
    use super::*;
    use lofty::prelude::{Accessor, TagExt};
    use lofty::tag::{Tag, TagType};

    #[test]
    fn parses_utf8_bom_lrc_with_bilingual_merge_multi_timestamp_and_offset() {
        let raw = "\u{FEFF}[ti:Song]\r\n[ar:Artist]\r\n[offset:500]\r\n[00:01.500][01:00.50]Hello <00:01.80>World\r\n[00:01.500]你好世界\r\n[00:10:25]Second line\r\n";
        let (is_synced, lines) = parse_lyrics_text(raw);
        assert!(is_synced);
        assert_eq!(lines.len(), 3);

        assert_eq!(lines[0].time_ms, Some(1_000));
        assert_eq!(lines[0].text, "Hello World");
        assert_eq!(lines[0].translation.as_deref(), Some("你好世界"));

        assert_eq!(lines[1].time_ms, Some(9_750));
        assert_eq!(lines[1].text, "Second line");

        assert_eq!(lines[2].time_ms, Some(60_000));
        assert_eq!(lines[2].text, "Hello World");
    }

    #[test]
    fn falls_back_to_plain_unsynced_lyrics_when_no_timestamps_present() {
        let raw = "First verse line\n\nSecond verse line\n";
        let (is_synced, lines) = parse_lyrics_text(raw);
        assert!(!is_synced);
        assert_eq!(lines.len(), 2);
        assert_eq!(lines[0].time_ms, None);
        assert_eq!(lines[0].text, "First verse line");
        assert_eq!(lines[1].text, "Second verse line");
    }

    #[test]
    fn decodes_gb18030_and_shift_jis_lrc_files_cleanly() {
        let (gb_bytes, _, _) = GB18030.encode("[00:05.00]玉骨 生来肌如雪\n");
        let decoded_gb = decode_lyrics_bytes(&gb_bytes);
        assert!(decoded_gb.contains("玉骨 生来肌如雪"));

        let (sjis_bytes, _, _) = SHIFT_JIS.encode("[00:34.23]ひらひら舞う光の中\n");
        let decoded_sjis = decode_lyrics_bytes(&sjis_bytes);
        assert!(decoded_sjis.contains("ひらひら舞う光の中"));
    }

    #[test]
    fn resolves_embedded_vs_lrc_priority_and_falls_back_cleanly() {
        let dir =
            std::env::temp_dir().join(format!("windchime_lyrics_test_{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();

        // Build a minimal valid WAV file with embedded ID3v2 USLT lyrics
        let wav_path = dir.join("demo_track.wav");
        let mut wav = Vec::new();
        wav.extend_from_slice(b"RIFF");
        wav.extend_from_slice(&36u32.to_le_bytes());
        wav.extend_from_slice(b"WAVE");
        wav.extend_from_slice(b"fmt ");
        wav.extend_from_slice(&16u32.to_le_bytes());
        wav.extend_from_slice(&1u16.to_le_bytes());
        wav.extend_from_slice(&2u16.to_le_bytes());
        wav.extend_from_slice(&44100u32.to_le_bytes());
        wav.extend_from_slice(&(44100u32 * 4).to_le_bytes());
        wav.extend_from_slice(&4u16.to_le_bytes());
        wav.extend_from_slice(&16u16.to_le_bytes());
        wav.extend_from_slice(b"data");
        wav.extend_from_slice(&0u32.to_le_bytes());
        std::fs::write(&wav_path, &wav).unwrap();

        let mut tag = Tag::new(TagType::Id3v2);
        tag.set_title("Demo".into());
        tag.insert_text(ItemKey::Lyrics, "[00:02.00]Embedded line".into());
        tag.save_to_path(&wav_path, lofty::config::WriteOptions::default())
            .unwrap();

        // 1. Only embedded exists -> both priorities resolve to Embedded
        let only_emb = resolve_track_lyrics(&wav_path, LyricsSourcePriority::LrcFirst);
        assert_eq!(only_emb.active_source, LyricsSourceKind::Embedded);
        assert!(only_emb.has_embedded);
        assert!(!only_emb.has_lrc_file);
        assert_eq!(only_emb.lines[0].text, "Embedded line");

        // 2. Add sidecar `.lrc` -> priority controls which source is active
        let lrc_path = dir.join("demo_track.lrc");
        std::fs::write(&lrc_path, "[00:03.00]Sidecar LRC line\n").unwrap();

        let emb_first = resolve_track_lyrics(&wav_path, LyricsSourcePriority::EmbeddedFirst);
        assert_eq!(emb_first.active_source, LyricsSourceKind::Embedded);
        assert!(emb_first.has_embedded && emb_first.has_lrc_file);
        assert_eq!(emb_first.lines[0].text, "Embedded line");

        let lrc_first = resolve_track_lyrics(&wav_path, LyricsSourcePriority::LrcFirst);
        assert_eq!(lrc_first.active_source, LyricsSourceKind::LrcFile);
        assert!(lrc_first.has_embedded && lrc_first.has_lrc_file);
        assert_eq!(lrc_first.lines[0].text, "Sidecar LRC line");

        // 3. Track with neither embedded nor LRC -> None
        let empty_wav = dir.join("instrumental.wav");
        std::fs::write(&empty_wav, &wav).unwrap();
        let none = resolve_track_lyrics(&empty_wav, LyricsSourcePriority::EmbeddedFirst);
        assert_eq!(none.active_source, LyricsSourceKind::None);
        assert!(!none.has_embedded && !none.has_lrc_file);
        assert!(none.lines.is_empty());

        let _ = std::fs::remove_dir_all(&dir);
    }
}
