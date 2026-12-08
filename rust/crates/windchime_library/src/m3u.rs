//! `.m3u` / `.m3u8` playlist parser and importer (doc/05 §1.3).
//!
//! - Auto-detects UTF-8 (with or without BOM) and falls back to GB18030 for legacy Chinese playlists.
//! - Normalizes Windows `\` separators to `/`, skips `#` comment lines, and resolves relative paths
//!   against the playlist file's parent directory.
//! - Uniquely identifies playlists by canonical `source_path` (eliminating the legacy invisible
//!   trailing-space hack for duplicate playlist names).

use std::path::{Component, Path, PathBuf};

use encoding_rs::GB18030;
use rusqlite::{params, Connection, OptionalExtension};

use crate::dao::{normalize_dir_path, normalize_file_path};
use crate::sort_key::compute_sort_key;
use crate::LibraryError;

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct M3uImportReport {
    pub playlist_id: i64,
    pub name: String,
    pub matched_tracks: u32,
    pub missing_entries: Vec<String>,
}

/// Returns whether a path is a `.m3u` or `.m3u8` playlist file.
pub fn is_m3u_path(path: &Path) -> bool {
    path.extension()
        .and_then(|e| e.to_str())
        .map(|s| s.eq_ignore_ascii_case("m3u") || s.eq_ignore_ascii_case("m3u8"))
        .unwrap_or(false)
}

/// Decodes raw playlist bytes (UTF-8 / UTF-8 BOM / GB18030 fallback) and extracts normalized entry paths.
pub fn parse_m3u_entries(raw_bytes: &[u8], playlist_parent: &Path) -> Vec<String> {
    let text = decode_playlist_text(raw_bytes);
    let mut entries = Vec::new();

    for raw_line in text.lines() {
        let line = raw_line.trim();
        if line.is_empty() || line.starts_with('#') {
            continue;
        }
        let normalized_line = line.replace('\\', "/");
        let resolved = resolve_playlist_entry(&normalized_line, playlist_parent);
        entries.push(resolved);
    }

    entries
}

/// Imports or updates an on-disk `.m3u`/`.m3u8` playlist into `playlists` + `playlist_tracks`.
pub fn import_m3u_file(
    conn: &Connection,
    m3u_path: &Path,
) -> Result<M3uImportReport, LibraryError> {
    let raw_bytes = std::fs::read(m3u_path)?;
    let mtime_ms = std::fs::metadata(m3u_path)?
        .modified()
        .ok()
        .and_then(|t| t.duration_since(std::time::UNIX_EPOCH).ok())
        .map(|d| d.as_millis() as i64)
        .unwrap_or(0);

    let name = m3u_path
        .file_stem()
        .and_then(|s| s.to_str())
        .unwrap_or("Playlist")
        .trim()
        .to_string();
    let sort_key = compute_sort_key(&name);
    let source_path = normalize_file_path(&m3u_path.to_string_lossy());
    let parent_path = m3u_path.parent().unwrap_or_else(|| Path::new(""));
    let parent_dir = normalize_dir_path(&parent_path.to_string_lossy());

    let entries = parse_m3u_entries(&raw_bytes, parent_path);

    conn.execute(
        "INSERT INTO playlists (name, sort_key, source_path, parent_dir, mtime_ms)
         VALUES (?1, ?2, ?3, ?4, ?5)
         ON CONFLICT(source_path) DO UPDATE SET
             name = excluded.name,
             sort_key = excluded.sort_key,
             parent_dir = excluded.parent_dir,
             mtime_ms = excluded.mtime_ms",
        params![name, sort_key, source_path, parent_dir, mtime_ms],
    )?;

    let playlist_id: i64 = conn.query_row(
        "SELECT id FROM playlists WHERE source_path = ?1",
        params![source_path],
        |r| r.get(0),
    )?;

    conn.execute(
        "DELETE FROM playlist_tracks WHERE playlist_id = ?1",
        params![playlist_id],
    )?;

    let mut matched_tracks: u32 = 0;
    let mut missing_entries = Vec::new();

    for entry in entries {
        let track_id: Option<i64> = conn
            .query_row(
                "SELECT id FROM tracks WHERE path = ?1",
                params![entry],
                |r| r.get(0),
            )
            .optional()?;

        if let Some(tid) = track_id {
            conn.execute(
                "INSERT INTO playlist_tracks (playlist_id, position, track_id)
                 VALUES (?1, ?2, ?3)",
                params![playlist_id, i64::from(matched_tracks), tid],
            )?;
            matched_tracks += 1;
        } else {
            missing_entries.push(entry);
        }
    }

    Ok(M3uImportReport {
        playlist_id,
        name,
        matched_tracks,
        missing_entries,
    })
}

fn decode_playlist_text(raw: &[u8]) -> String {
    let without_bom = raw.strip_prefix(&[0xEF, 0xBB, 0xBF]).unwrap_or(raw);
    if let Ok(utf8) = std::str::from_utf8(without_bom) {
        utf8.to_string()
    } else {
        let (decoded, _, _) = GB18030.decode(without_bom);
        decoded.into_owned()
    }
}

fn resolve_playlist_entry(entry: &str, parent_dir: &Path) -> String {
    let is_windows_drive = entry.len() >= 2 && entry.as_bytes()[1] == b':';
    let is_unix_abs = entry.starts_with('/');
    let joined = if is_windows_drive || is_unix_abs {
        PathBuf::from(entry)
    } else {
        parent_dir.join(entry)
    };
    normalize_file_path(&clean_lexical_path(&joined).to_string_lossy())
}

fn clean_lexical_path(path: &Path) -> PathBuf {
    let mut out = PathBuf::new();
    for comp in path.components() {
        match comp {
            Component::CurDir => {}
            Component::ParentDir => {
                out.pop();
            }
            other => out.push(other.as_os_str()),
        }
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parses_utf8_bom_and_gb18030_m3u_with_relative_and_windows_paths() {
        let parent = Path::new("/music/playlists");
        let utf8_bom =
            b"\xEF\xBB\xBF#EXTM3U\n#EXTINF:210,Song\n..\\albums\\track1.flac\n/music/direct.dsf\n";
        let entries = parse_m3u_entries(utf8_bom, parent);
        assert_eq!(
            entries,
            vec!["/music/albums/track1.flac", "/music/direct.dsf"]
        );

        // GB18030 encoded Chinese filename
        let (gbk_bytes, _, _) = GB18030.encode("周杰伦/夜曲.flac\n");
        let gbk_entries = parse_m3u_entries(&gbk_bytes, Path::new("/music"));
        assert_eq!(gbk_entries, vec!["/music/周杰伦/夜曲.flac"]);
    }
}
