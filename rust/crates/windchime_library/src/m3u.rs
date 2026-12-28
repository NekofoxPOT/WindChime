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
        "INSERT INTO playlists (name, sort_key, source_path, parent_dir, mtime_ms, kind, updated_at_ms)
         VALUES (?1, ?2, ?3, ?4, ?5, 'external', ?5)
         ON CONFLICT(source_path) DO UPDATE SET
             name = excluded.name,
             sort_key = excluded.sort_key,
             parent_dir = excluded.parent_dir,
             mtime_ms = excluded.mtime_ms,
             kind = 'external',
             updated_at_ms = excluded.mtime_ms",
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

/// Imports an `.m3u` / `.m3u8` file as an independent **internal** playlist (`kind = 'internal'`),
/// matching exact normalized paths first and falling back to basename (`tracks.file_name`)
/// for SAF-staged copies whose original folder prefix was stripped by Android.
pub fn import_m3u_as_internal(
    conn: &Connection,
    m3u_path: &Path,
    custom_name: Option<&str>,
    now_ms: i64,
) -> Result<M3uImportReport, LibraryError> {
    let raw_bytes = std::fs::read(m3u_path)?;
    let fallback_name = m3u_path
        .file_stem()
        .and_then(|s| s.to_str())
        .unwrap_or("Playlist")
        .trim()
        .to_string();
    let name = custom_name
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .map(str::to_string)
        .unwrap_or(fallback_name);
    let sort_key = compute_sort_key(&name);
    let parent_path = m3u_path.parent().unwrap_or_else(|| Path::new(""));
    let entries = parse_m3u_entries(&raw_bytes, parent_path);

    conn.execute(
        "INSERT INTO playlists (name, sort_key, source_path, parent_dir, mtime_ms, kind, updated_at_ms, description)
         VALUES (?1, ?2, NULL, '', NULL, 'internal', ?3, '')",
        params![name, sort_key, now_ms],
    )?;
    let playlist_id = conn.last_insert_rowid();

    let mut matched_tracks: u32 = 0;
    let mut missing_entries = Vec::new();
    let mut seen_track_ids = std::collections::HashSet::new();

    for entry in entries {
        let mut track_id: Option<i64> = conn
            .query_row(
                "SELECT id FROM tracks WHERE path = ?1",
                params![entry],
                |r| r.get(0),
            )
            .optional()?;

        if track_id.is_none() {
            if let Some(base_name) = entry.rsplit('/').next().filter(|s| !s.is_empty()) {
                track_id = conn
                    .query_row(
                        "SELECT id FROM tracks WHERE file_name = ?1 ORDER BY id ASC LIMIT 1",
                        params![base_name],
                        |r| r.get(0),
                    )
                    .optional()?;
            }
        }

        if let Some(tid) = track_id {
            if seen_track_ids.insert(tid) {
                conn.execute(
                    "INSERT INTO playlist_tracks (playlist_id, position, track_id)
                     VALUES (?1, ?2, ?3)",
                    params![playlist_id, i64::from(matched_tracks), tid],
                )?;
                matched_tracks += 1;
            }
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

/// Exports a playlist's ordered tracks to a UTF-8 `.m3u` file with `#EXTM3U` / `#EXTINF` metadata.
///
/// When `relative_paths` is `true`, track locations are serialized relative to `base_dir`
/// (or to `dest_path`'s parent directory when sharing a meaningful directory root, otherwise
/// falling back to the longest common directory prefix of the exported tracks).
pub fn export_playlist_m3u(
    conn: &Connection,
    playlist_id: i64,
    dest_path: &Path,
    relative_paths: bool,
    base_dir: Option<&Path>,
) -> Result<u32, LibraryError> {
    let mut stmt = conn.prepare(
        "SELECT t.path, t.title, t.artist_display, t.duration_ms
         FROM playlist_tracks pt
         INNER JOIN tracks t ON t.id = pt.track_id
         WHERE pt.playlist_id = ?1
         ORDER BY pt.position ASC",
    )?;
    let rows = stmt.query_map(params![playlist_id], |r| {
        Ok((
            r.get::<_, String>(0)?,
            r.get::<_, String>(1)?,
            r.get::<_, String>(2)?,
            r.get::<_, i64>(3)?.max(0) as u64,
        ))
    })?;

    let mut entries = Vec::new();
    for row in rows {
        entries.push(row?);
    }

    let anchor = if relative_paths {
        resolve_relative_anchor(&entries, dest_path, base_dir)
    } else {
        None
    };

    let mut content = String::from("#EXTM3U\n");
    for (path, title, artist, duration_ms) in &entries {
        let secs = duration_ms / 1000;
        let out_path = match &anchor {
            Some(base) => compute_relative_path(path, base).unwrap_or_else(|| path.clone()),
            None => path.clone(),
        };
        content.push_str(&format!("#EXTINF:{secs},{artist} - {title}\n{out_path}\n"));
    }

    if let Some(parent) = dest_path.parent() {
        if !parent.as_os_str().is_empty() {
            std::fs::create_dir_all(parent)?;
        }
    }
    std::fs::write(dest_path, content.as_bytes())?;
    Ok(entries.len() as u32)
}

fn split_normalized_segments(raw: &str) -> (String, Vec<String>) {
    let norm = raw.replace('\\', "/");
    if norm.len() >= 2 && norm.as_bytes()[1] == b':' {
        let drive = norm[..2].to_ascii_uppercase();
        let rest = norm[2..].trim_start_matches('/');
        let segs = rest
            .split('/')
            .filter(|s| !s.is_empty() && *s != ".")
            .map(str::to_string)
            .collect();
        (drive, segs)
    } else if norm.starts_with('/') {
        let segs = norm
            .trim_start_matches('/')
            .split('/')
            .filter(|s| !s.is_empty() && *s != ".")
            .map(str::to_string)
            .collect();
        ("/".to_string(), segs)
    } else {
        let segs = norm
            .split('/')
            .filter(|s| !s.is_empty() && *s != ".")
            .map(str::to_string)
            .collect();
        (String::new(), segs)
    }
}

fn resolve_relative_anchor(
    entries: &[(String, String, String, u64)],
    dest_path: &Path,
    base_dir: Option<&Path>,
) -> Option<String> {
    if let Some(base) = base_dir {
        let s = base.to_string_lossy().trim().to_string();
        if !s.is_empty() {
            return Some(s);
        }
    }
    if let Some(parent) = dest_path.parent() {
        let parent_str = parent.to_string_lossy().trim().to_string();
        if !parent_str.is_empty() {
            if let Some((first_path, _, _, _)) = entries.first() {
                let (p_root, p_segs) = split_normalized_segments(&parent_str);
                let (t_root, t_segs) = split_normalized_segments(first_path);
                let shared = p_segs
                    .iter()
                    .zip(t_segs.iter())
                    .take_while(|(a, b)| a == b)
                    .count();
                // Use dest_path's parent when it lives under the same storage volume
                // (not Android's private /data/user/0/.../cache staging directory).
                if p_root == t_root && (!p_root.is_empty() && (shared >= 1 || p_root != "/")) {
                    return Some(parent_str);
                }
            }
        }
    }
    // Fallback: longest common directory across all playlist tracks.
    let mut common_root: Option<String> = None;
    let mut common_segs: Option<Vec<String>> = None;
    for (path, _, _, _) in entries {
        let (root, mut segs) = split_normalized_segments(path);
        // Strip filename to get directory segments.
        if !segs.is_empty() {
            segs.pop();
        }
        match (&common_root, &mut common_segs) {
            (None, None) => {
                common_root = Some(root);
                common_segs = Some(segs);
            }
            (Some(r), Some(cur)) => {
                if r != &root {
                    return None;
                }
                let keep = cur.iter().zip(segs.iter()).take_while(|(a, b)| a == b).count();
                cur.truncate(keep);
            }
            _ => {}
        }
    }
    let root = common_root?;
    let segs = common_segs?;
    if root == "/" {
        Some(format!("/{}", segs.join("/")))
    } else if !root.is_empty() {
        if segs.is_empty() {
            Some(format!("{root}/"))
        } else {
            Some(format!("{root}/{}", segs.join("/")))
        }
    } else if !segs.is_empty() {
        Some(segs.join("/"))
    } else {
        None
    }
}

fn compute_relative_path(track_path: &str, base_dir: &str) -> Option<String> {
    let (t_root, t_segs) = split_normalized_segments(track_path);
    let (b_root, b_segs) = split_normalized_segments(base_dir);
    if t_root != b_root {
        return None;
    }
    let common = t_segs
        .iter()
        .zip(b_segs.iter())
        .take_while(|(a, b)| a == b)
        .count();
    // Avoid generating absurd cross-partition paths on Android (e.g. /data/... vs /storage/...).
    if t_root == "/" && common == 0 {
        return None;
    }
    let mut rel_parts: Vec<String> = Vec::new();
    for _ in common..b_segs.len() {
        rel_parts.push("..".to_string());
    }
    for seg in &t_segs[common..] {
        rel_parts.push(seg.clone());
    }
    if rel_parts.is_empty() {
        None
    } else {
        Some(rel_parts.join("/"))
    }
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
