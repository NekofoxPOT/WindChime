//! Pure-Rust `.nwce` backup & restore engine (D19, zero external crates).
//!
//! Format envelope (deterministic UTF-8 text with FIPS 180-4 SHA-256 integrity hash):
//! ```text
//! NWCE_MAGIC=WINDCHIME_BACKUP
//! NWCE_VERSION=1
//! NWCE_SHA256=<64 lowercase hex chars>
//! ---PAYLOAD---
//! KV\t<key>\t<value>
//! FAV\t<fingerprint>\t<fallback_path>\t<created_at_ms>
//! PL\t<name>\t<description>\t<updated_at_ms>
//! PLI\t<fingerprint>\t<path>\t<file_name>
//! AVATAR_B64\t<ext>\t<base64>
//! ```
//!
//! Audio files and cover caches are intentionally excluded. External `.m3u` playlists
//! are never overwritten during restore.

use std::collections::HashSet;
use std::path::Path;

use rusqlite::{params, Connection, OptionalExtension};

use crate::dao::{create_internal_playlist, set_kv};
use crate::LibraryError;

pub const NWCE_MAGIC: &str = "WINDCHIME_BACKUP";
pub const NWCE_VERSION: u32 = 1;
const PAYLOAD_MARKER: &str = "---PAYLOAD---\n";
const MAX_AVATAR_BYTES: usize = 4 * 1024 * 1024; // 4 MiB safety cap

/// Summary returned by both export and import `.nwce` operations.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct NwceBackupReport {
    pub settings_count: u32,
    pub favorites_count: u32,
    pub playlists_count: u32,
    pub matched_playlist_tracks: u32,
    pub has_avatar: bool,
    pub restored_avatar_path: Option<String>,
}

fn should_skip_kv_key(key: &str) -> bool {
    matches!(
        key,
        "scan_generation" | "sort_key_version" | "ui.settings_avatar_path"
    )
}

fn escape_field(raw: &str) -> String {
    let mut out = String::with_capacity(raw.len());
    for ch in raw.chars() {
        match ch {
            '\\' => out.push_str("\\\\"),
            '\t' => out.push_str("\\t"),
            '\n' => out.push_str("\\n"),
            '\r' => out.push_str("\\r"),
            other => out.push(other),
        }
    }
    out
}

fn unescape_field(raw: &str) -> Result<String, LibraryError> {
    let mut out = String::with_capacity(raw.len());
    let mut chars = raw.chars();
    while let Some(ch) = chars.next() {
        if ch == '\\' {
            match chars.next() {
                Some('\\') => out.push('\\'),
                Some('t') => out.push('\t'),
                Some('n') => out.push('\n'),
                Some('r') => out.push('\r'),
                Some(other) => {
                    return Err(LibraryError::InvalidBackup(format!(
                        "unknown escape sequence \\{other}"
                    )))
                }
                None => {
                    return Err(LibraryError::InvalidBackup(
                        "dangling escape backslash".to_string(),
                    ))
                }
            }
        } else {
            out.push(ch);
        }
    }
    Ok(out)
}

fn sanitize_avatar_ext(path: &Path) -> String {
    let ext = path
        .extension()
        .and_then(|s| s.to_str())
        .unwrap_or("jpg")
        .trim()
        .to_ascii_lowercase();
    match ext.as_str() {
        "png" | "webp" | "jpeg" | "jpg" => ext,
        _ => "jpg".to_string(),
    }
}

/// Exports user preferences (`app_kv`), fingerprint favorites, internal playlists,
/// and optional avatar image into a checksummed `.nwce` file.
pub fn export_nwce_backup(
    conn: &Connection,
    dest_path: &Path,
    avatar_path: Option<&Path>,
) -> Result<NwceBackupReport, LibraryError> {
    let mut payload = String::new();
    let mut settings_count: u32 = 0;
    let mut favorites_count: u32 = 0;
    let mut playlists_count: u32 = 0;
    let mut matched_playlist_tracks: u32 = 0;
    let mut has_avatar = false;

    // 1. Export app_kv settings
    {
        let mut stmt = conn.prepare("SELECT key, value FROM app_kv ORDER BY key ASC")?;
        let rows = stmt.query_map([], |row| {
            Ok((row.get::<_, String>(0)?, row.get::<_, String>(1)?))
        })?;
        for row in rows {
            let (key, value) = row?;
            if should_skip_kv_key(&key) {
                continue;
            }
            payload.push_str("KV\t");
            payload.push_str(&escape_field(&key));
            payload.push('\t');
            payload.push_str(&escape_field(&value));
            payload.push('\n');
            settings_count += 1;
        }
    }

    // 2. Export favorites bound to BLAKE3 content fingerprint
    {
        let mut stmt = conn.prepare(
            "SELECT content_fingerprint, fallback_path, created_at_ms
             FROM favorites
             ORDER BY created_at_ms ASC, content_fingerprint ASC",
        )?;
        let rows = stmt.query_map([], |row| {
            Ok((
                row.get::<_, String>(0)?,
                row.get::<_, String>(1)?,
                row.get::<_, i64>(2)?,
            ))
        })?;
        for row in rows {
            let (fp, fallback_path, created_at_ms) = row?;
            payload.push_str("FAV\t");
            payload.push_str(&escape_field(&fp));
            payload.push('\t');
            payload.push_str(&escape_field(&fallback_path));
            payload.push('\t');
            payload.push_str(&created_at_ms.to_string());
            payload.push('\n');
            favorites_count += 1;
        }
    }

    // 3. Export internal playlists only (external `.m3u` playlists remain scanner-managed)
    {
        let mut pl_stmt = conn.prepare(
            "SELECT id, name, description, updated_at_ms
             FROM playlists
             WHERE kind = 'internal'
             ORDER BY sort_key ASC, id ASC",
        )?;
        let playlists: Vec<(i64, String, String, i64)> = pl_stmt
            .query_map([], |row| {
                Ok((
                    row.get(0)?,
                    row.get(1)?,
                    row.get::<_, Option<String>>(2)?.unwrap_or_default(),
                    row.get::<_, Option<i64>>(3)?.unwrap_or(0),
                ))
            })?
            .collect::<Result<Vec<_>, _>>()?;

        let mut item_stmt = conn.prepare(
            "SELECT t.content_fingerprint, t.path, t.file_name
             FROM playlist_tracks pt
             INNER JOIN tracks t ON t.id = pt.track_id
             WHERE pt.playlist_id = ?1
             ORDER BY pt.position ASC",
        )?;

        for (pl_id, name, desc, updated_at_ms) in playlists {
            payload.push_str("PL\t");
            payload.push_str(&escape_field(&name));
            payload.push('\t');
            payload.push_str(&escape_field(&desc));
            payload.push('\t');
            payload.push_str(&updated_at_ms.to_string());
            payload.push('\n');
            playlists_count += 1;

            let items = item_stmt.query_map(params![pl_id], |row| {
                Ok((
                    row.get::<_, String>(0)?,
                    row.get::<_, String>(1)?,
                    row.get::<_, String>(2)?,
                ))
            })?;
            for item in items {
                let (fp, path, file_name) = item?;
                payload.push_str("PLI\t");
                payload.push_str(&escape_field(&fp));
                payload.push('\t');
                payload.push_str(&escape_field(&path));
                payload.push('\t');
                payload.push_str(&escape_field(&file_name));
                payload.push('\n');
                matched_playlist_tracks += 1;
            }
        }
    }

    // 4. Optional avatar bytes
    if let Some(av_path) = avatar_path {
        if av_path.is_file() {
            let bytes = std::fs::read(av_path)?;
            if !bytes.is_empty() && bytes.len() <= MAX_AVATAR_BYTES {
                let ext = sanitize_avatar_ext(av_path);
                let b64 = base64_encode(&bytes);
                payload.push_str("AVATAR_B64\t");
                payload.push_str(&escape_field(&ext));
                payload.push('\t');
                payload.push_str(&b64);
                payload.push('\n');
                has_avatar = true;
            }
        }
    }

    let hash = sha256_hex(payload.as_bytes());
    let mut envelope = String::with_capacity(payload.len() + 160);
    envelope.push_str("NWCE_MAGIC=");
    envelope.push_str(NWCE_MAGIC);
    envelope.push('\n');
    envelope.push_str("NWCE_VERSION=");
    envelope.push_str(&NWCE_VERSION.to_string());
    envelope.push('\n');
    envelope.push_str("NWCE_SHA256=");
    envelope.push_str(&hash);
    envelope.push('\n');
    envelope.push_str(PAYLOAD_MARKER);
    envelope.push_str(&payload);

    if let Some(parent) = dest_path.parent() {
        if !parent.as_os_str().is_empty() {
            std::fs::create_dir_all(parent)?;
        }
    }
    let tmp_path = dest_path.with_extension("nwce.tmp");
    std::fs::write(&tmp_path, envelope.as_bytes())?;
    if let Err(err) = std::fs::rename(&tmp_path, dest_path) {
        let _ = std::fs::remove_file(&tmp_path);
        return Err(LibraryError::Io(err));
    }

    Ok(NwceBackupReport {
        settings_count,
        favorites_count,
        playlists_count,
        matched_playlist_tracks,
        has_avatar,
        restored_avatar_path: None,
    })
}

struct ParsedPlaylist {
    name: String,
    description: String,
    updated_at_ms: i64,
    items: Vec<(String, String, String)>, // (fingerprint, path, file_name)
}

/// Validates checksum and restores a `.nwce` backup by overwriting settings,
/// favorites, and internal playlists (external `.m3u` playlists are untouched).
pub fn import_nwce_backup(
    conn: &mut Connection,
    src_path: &Path,
    avatar_dest_dir: Option<&Path>,
    now_ms: i64,
) -> Result<NwceBackupReport, LibraryError> {
    let raw = std::fs::read_to_string(src_path).map_err(|e| match e.kind() {
        std::io::ErrorKind::InvalidData => {
            LibraryError::InvalidBackup("file is not valid UTF-8 .nwce backup".to_string())
        }
        _ => LibraryError::Io(e),
    })?;

    let marker_pos = raw.find(PAYLOAD_MARKER).ok_or_else(|| {
        LibraryError::InvalidBackup("missing payload delimiter in .nwce file".to_string())
    })?;
    let header = &raw[..marker_pos];
    let payload = &raw[marker_pos + PAYLOAD_MARKER.len()..];

    let mut magic: Option<&str> = None;
    let mut version: Option<u32> = None;
    let mut expected_sha: Option<&str> = None;

    for line in header.lines() {
        if let Some(v) = line.strip_prefix("NWCE_MAGIC=") {
            magic = Some(v.trim());
        } else if let Some(v) = line.strip_prefix("NWCE_VERSION=") {
            version = v.trim().parse::<u32>().ok();
        } else if let Some(v) = line.strip_prefix("NWCE_SHA256=") {
            expected_sha = Some(v.trim());
        }
    }

    if magic != Some(NWCE_MAGIC) {
        return Err(LibraryError::InvalidBackup(
            "invalid .nwce magic header".to_string(),
        ));
    }
    if version != Some(NWCE_VERSION) {
        return Err(LibraryError::InvalidBackup(format!(
            "unsupported .nwce version: {version:?}"
        )));
    }
    let expected = expected_sha.ok_or_else(|| {
        LibraryError::InvalidBackup("missing SHA-256 checksum header".to_string())
    })?;
    let actual = sha256_hex(payload.as_bytes());
    if !actual.eq_ignore_ascii_case(expected) {
        return Err(LibraryError::InvalidBackup(
            "SHA-256 checksum mismatch (file corrupted or modified)".to_string(),
        ));
    }

    let mut kvs: Vec<(String, String)> = Vec::new();
    let mut favs: Vec<(String, String, i64)> = Vec::new();
    let mut playlists: Vec<ParsedPlaylist> = Vec::new();
    let mut avatar_payload: Option<(String, Vec<u8>)> = None;

    for line in payload.lines() {
        if line.is_empty() {
            continue;
        }
        let mut parts = line.splitn(4, '\t');
        let tag = parts.next().unwrap_or_default();
        match tag {
            "KV" => {
                let k = parts.next().ok_or_else(|| {
                    LibraryError::InvalidBackup("malformed KV record".to_string())
                })?;
                let v = parts
                    .next()
                    .ok_or_else(|| LibraryError::InvalidBackup("malformed KV value".to_string()))?;
                let key = unescape_field(k)?;
                if !should_skip_kv_key(&key) {
                    kvs.push((key, unescape_field(v)?));
                }
            }
            "FAV" => {
                let fp = parts
                    .next()
                    .ok_or_else(|| LibraryError::InvalidBackup("malformed FAV fp".to_string()))?;
                let fallback = parts.next().unwrap_or_default();
                let created_ms = parts
                    .next()
                    .and_then(|s| s.parse::<i64>().ok())
                    .unwrap_or(now_ms);
                favs.push((unescape_field(fp)?, unescape_field(fallback)?, created_ms));
            }
            "PL" => {
                let name = parts
                    .next()
                    .ok_or_else(|| LibraryError::InvalidBackup("malformed PL name".to_string()))?;
                let desc = parts.next().unwrap_or_default();
                let updated_ms = parts
                    .next()
                    .and_then(|s| s.parse::<i64>().ok())
                    .unwrap_or(now_ms);
                playlists.push(ParsedPlaylist {
                    name: unescape_field(name)?,
                    description: unescape_field(desc)?,
                    updated_at_ms: updated_ms,
                    items: Vec::new(),
                });
            }
            "PLI" => {
                let fp = parts
                    .next()
                    .ok_or_else(|| LibraryError::InvalidBackup("malformed PLI fp".to_string()))?;
                let path = parts.next().unwrap_or_default();
                let file_name = parts.next().unwrap_or_default();
                if let Some(last) = playlists.last_mut() {
                    last.items.push((
                        unescape_field(fp)?,
                        unescape_field(path)?,
                        unescape_field(file_name)?,
                    ));
                }
            }
            "AVATAR_B64" => {
                let ext = unescape_field(parts.next().unwrap_or("jpg"))?;
                let b64 = parts.next().ok_or_else(|| {
                    LibraryError::InvalidBackup("malformed AVATAR_B64 record".to_string())
                })?;
                let decoded = base64_decode(b64.trim()).map_err(LibraryError::InvalidBackup)?;
                if !decoded.is_empty() && decoded.len() <= MAX_AVATAR_BYTES {
                    let safe_ext = match ext.to_ascii_lowercase().as_str() {
                        "png" | "webp" | "jpeg" | "jpg" => ext.to_ascii_lowercase(),
                        _ => "jpg".to_string(),
                    };
                    avatar_payload = Some((safe_ext, decoded));
                }
            }
            _ => {
                // Ignore unknown future tags gracefully when version matches
            }
        }
    }

    let mut restored_avatar_path: Option<String> = None;
    let has_avatar = avatar_payload.is_some();
    if let (Some((ext, bytes)), Some(dest_dir)) = (avatar_payload, avatar_dest_dir) {
        std::fs::create_dir_all(dest_dir)?;
        let out_file = dest_dir.join(format!("settings_avatar_restored.{ext}"));
        std::fs::write(&out_file, &bytes)?;
        restored_avatar_path = Some(out_file.to_string_lossy().into_owned());
    }

    let mut settings_count: u32 = 0;
    let mut favorites_count: u32 = 0;
    let mut playlists_count: u32 = 0;
    let mut matched_playlist_tracks: u32 = 0;

    let tx = conn.transaction()?;

    // 1. Restore KV settings (overwrite backed-up keys)
    for (k, v) in &kvs {
        set_kv(&tx, k, v, now_ms)?;
        settings_count += 1;
    }
    if let Some(ref av_path) = restored_avatar_path {
        set_kv(&tx, "ui.settings_avatar_path", av_path, now_ms)?;
    }

    // 2. Restore favorites (overwrite existing favorites table)
    tx.execute("DELETE FROM favorites", [])?;
    for (fp, fallback_path, created_ms) in &favs {
        let track_id: Option<i64> = tx
            .query_row(
                "SELECT id FROM tracks WHERE content_fingerprint = ?1 LIMIT 1",
                params![fp],
                |row| row.get(0),
            )
            .optional()?
            .or_else(|| {
                if fallback_path.is_empty() {
                    return None;
                }
                tx.query_row(
                    "SELECT id FROM tracks WHERE path = ?1 LIMIT 1",
                    params![fallback_path],
                    |row| row.get(0),
                )
                .optional()
                .ok()
                .flatten()
            });
        tx.execute(
            "INSERT OR REPLACE INTO favorites (content_fingerprint, last_track_id, fallback_path, created_at_ms)
             VALUES (?1, ?2, ?3, ?4)",
            params![fp, track_id, fallback_path, created_ms],
        )?;
        favorites_count += 1;
    }

    // 3. Restore internal playlists only (external `.m3u` playlists remain untouched)
    tx.execute("DELETE FROM playlists WHERE kind = 'internal'", [])?;
    for pl in &playlists {
        if pl.name.trim().is_empty() {
            continue;
        }
        let created = create_internal_playlist(&tx, pl.name.trim(), pl.updated_at_ms)?;
        if !pl.description.is_empty() {
            tx.execute(
                "UPDATE playlists SET description = ?1 WHERE id = ?2",
                params![pl.description, created.id],
            )?;
        }
        let mut seen_track_ids = HashSet::new();
        let mut pos: i64 = 0;
        for (fp, path, file_name) in &pl.items {
            let resolved = resolve_track_id(&tx, fp, path, file_name)?;
            if let Some(tid) = resolved {
                if seen_track_ids.insert(tid) {
                    tx.execute(
                        "INSERT INTO playlist_tracks (playlist_id, position, track_id) VALUES (?1, ?2, ?3)",
                        params![created.id, pos, tid],
                    )?;
                    pos += 1;
                    matched_playlist_tracks += 1;
                }
            }
        }
        playlists_count += 1;
    }

    tx.commit()?;

    Ok(NwceBackupReport {
        settings_count,
        favorites_count,
        playlists_count,
        matched_playlist_tracks,
        has_avatar,
        restored_avatar_path,
    })
}

fn resolve_track_id(
    conn: &Connection,
    fingerprint: &str,
    path: &str,
    file_name: &str,
) -> Result<Option<i64>, LibraryError> {
    if !fingerprint.is_empty() {
        if let Some(id) = conn
            .query_row(
                "SELECT id FROM tracks WHERE content_fingerprint = ?1 LIMIT 1",
                params![fingerprint],
                |row| row.get(0),
            )
            .optional()?
        {
            return Ok(Some(id));
        }
    }
    if !path.is_empty() {
        if let Some(id) = conn
            .query_row(
                "SELECT id FROM tracks WHERE path = ?1 LIMIT 1",
                params![path],
                |row| row.get(0),
            )
            .optional()?
        {
            return Ok(Some(id));
        }
    }
    if !file_name.is_empty() {
        if let Some(id) = conn
            .query_row(
                "SELECT id FROM tracks WHERE file_name = ?1 LIMIT 1",
                params![file_name],
                |row| row.get(0),
            )
            .optional()?
        {
            return Ok(Some(id));
        }
    }
    Ok(None)
}

// ============================================================================
// Pure-Rust FIPS 180-4 SHA-256 (zero external crate dependencies)
// ============================================================================

const SHA256_K: [u32; 64] = [
    0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
    0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
    0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
    0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
    0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
    0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
    0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
    0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2,
];

/// Computes lowercase hex-encoded SHA-256 digest of [data].
pub fn sha256_hex(data: &[u8]) -> String {
    let mut h: [u32; 8] = [
        0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a, 0x510e527f, 0x9b05688c, 0x1f83d9ab,
        0x5be0cd19,
    ];

    let bit_len = (data.len() as u64) * 8;
    let mut padded = Vec::with_capacity(data.len() + 72);
    padded.extend_from_slice(data);
    padded.push(0x80);
    while (padded.len() % 64) != 56 {
        padded.push(0x00);
    }
    padded.extend_from_slice(&bit_len.to_be_bytes());

    let mut w = [0u32; 64];
    for chunk in padded.as_chunks::<64>().0 {
        for (i, word) in w.iter_mut().take(16).enumerate() {
            let j = i * 4;
            *word = u32::from_be_bytes([chunk[j], chunk[j + 1], chunk[j + 2], chunk[j + 3]]);
        }
        for i in 16..64 {
            let s0 = w[i - 15].rotate_right(7) ^ w[i - 15].rotate_right(18) ^ (w[i - 15] >> 3);
            let s1 = w[i - 2].rotate_right(17) ^ w[i - 2].rotate_right(19) ^ (w[i - 2] >> 10);
            w[i] = w[i - 16]
                .wrapping_add(s0)
                .wrapping_add(w[i - 7])
                .wrapping_add(s1);
        }

        let [mut a, mut b, mut c, mut d, mut e, mut f, mut g, mut hh] = h;
        for i in 0..64 {
            let s1 = e.rotate_right(6) ^ e.rotate_right(11) ^ e.rotate_right(25);
            let ch = (e & f) ^ ((!e) & g);
            let temp1 = hh
                .wrapping_add(s1)
                .wrapping_add(ch)
                .wrapping_add(SHA256_K[i])
                .wrapping_add(w[i]);
            let s0 = a.rotate_right(2) ^ a.rotate_right(13) ^ a.rotate_right(22);
            let maj = (a & b) ^ (a & c) ^ (b & c);
            let temp2 = s0.wrapping_add(maj);

            hh = g;
            g = f;
            f = e;
            e = d.wrapping_add(temp1);
            d = c;
            c = b;
            b = a;
            a = temp1.wrapping_add(temp2);
        }

        h[0] = h[0].wrapping_add(a);
        h[1] = h[1].wrapping_add(b);
        h[2] = h[2].wrapping_add(c);
        h[3] = h[3].wrapping_add(d);
        h[4] = h[4].wrapping_add(e);
        h[5] = h[5].wrapping_add(f);
        h[6] = h[6].wrapping_add(g);
        h[7] = h[7].wrapping_add(hh);
    }

    let mut out = String::with_capacity(64);
    for word in h {
        for byte in word.to_be_bytes() {
            const HEX: &[u8; 16] = b"0123456789abcdef";
            out.push(HEX[(byte >> 4) as usize] as char);
            out.push(HEX[(byte & 0x0f) as usize] as char);
        }
    }
    out
}

// ============================================================================
// Minimal Standard Base64 (RFC 4648)
// ============================================================================

const B64_TABLE: &[u8; 64] = b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";

fn base64_encode(input: &[u8]) -> String {
    let mut out = String::with_capacity(input.len().div_ceil(3) * 4);
    for chunk in input.chunks(3) {
        let b0 = chunk[0] as u32;
        let b1 = if chunk.len() > 1 { chunk[1] as u32 } else { 0 };
        let b2 = if chunk.len() > 2 { chunk[2] as u32 } else { 0 };
        let n = (b0 << 16) | (b1 << 8) | b2;
        out.push(B64_TABLE[((n >> 18) & 63) as usize] as char);
        out.push(B64_TABLE[((n >> 12) & 63) as usize] as char);
        if chunk.len() > 1 {
            out.push(B64_TABLE[((n >> 6) & 63) as usize] as char);
        } else {
            out.push('=');
        }
        if chunk.len() > 2 {
            out.push(B64_TABLE[(n & 63) as usize] as char);
        } else {
            out.push('=');
        }
    }
    out
}

fn b64_val(byte: u8) -> Option<u8> {
    match byte {
        b'A'..=b'Z' => Some(byte - b'A'),
        b'a'..=b'z' => Some(byte - b'a' + 26),
        b'0'..=b'9' => Some(byte - b'0' + 52),
        b'+' => Some(62),
        b'/' => Some(63),
        _ => None,
    }
}

fn base64_decode(input: &str) -> Result<Vec<u8>, String> {
    let bytes: Vec<u8> = input.bytes().filter(|b| !b.is_ascii_whitespace()).collect();
    if bytes.is_empty() {
        return Ok(Vec::new());
    }
    if !bytes.len().is_multiple_of(4) {
        return Err("invalid base64 length".to_string());
    }
    let mut out = Vec::with_capacity((bytes.len() / 4) * 3);
    for chunk in bytes.as_chunks::<4>().0 {
        let a = b64_val(chunk[0]).ok_or_else(|| "invalid base64 char".to_string())?;
        let b = b64_val(chunk[1]).ok_or_else(|| "invalid base64 char".to_string())?;
        let n_hi = ((a as u32) << 18) | ((b as u32) << 12);
        out.push(((n_hi >> 16) & 0xff) as u8);
        if chunk[2] != b'=' {
            let c = b64_val(chunk[2]).ok_or_else(|| "invalid base64 char".to_string())?;
            let n_mid = n_hi | ((c as u32) << 6);
            out.push(((n_mid >> 8) & 0xff) as u8);
            if chunk[3] != b'=' {
                let d = b64_val(chunk[3]).ok_or_else(|| "invalid base64 char".to_string())?;
                let n_all = n_mid | (d as u32);
                out.push((n_all & 0xff) as u8);
            }
        }
    }
    Ok(out)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::dao::{
        add_track_to_playlist, list_kv, list_playlists, toggle_favorite, upsert_track,
        UpsertTrackInput,
    };
    use crate::schema::init_database;
    use windchime_metadata::AudioFormat;

    fn sample_track(path: &str, title: &str, fp: &str) -> UpsertTrackInput {
        UpsertTrackInput {
            path: path.to_string(),
            source_type: "library".to_string(),
            root_dir: "/music".to_string(),
            parent_dir: "/music".to_string(),
            file_name: path.rsplit('/').next().unwrap_or(path).to_string(),
            file_size: 4096,
            mtime_ms: 1000,
            inode: None,
            content_fingerprint: fp.to_string(),
            format: AudioFormat::Flac,
            codec: "flac".to_string(),
            channels: 2,
            sample_rate_hz: 96_000,
            bit_depth: 24,
            bitrate_bps: 2_500_000,
            duration_ms: 180_000,
            title: title.to_string(),
            artist_display: "Artist".to_string(),
            explicit_artists: vec!["Artist".to_string()],
            album_name: "Album".to_string(),
            album_artist: "Artist".to_string(),
            genre: "Pop".to_string(),
            track_number: Some(1),
            disc_number: Some(1),
            year: Some(2026),
            cover_hash: None,
            has_embedded_lyrics: false,
            last_seen_gen: 1,
            added_at_ms: 1000,
        }
    }

    #[test]
    fn sha256_matches_nist_vectors() {
        assert_eq!(
            sha256_hex(b""),
            "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
        );
        assert_eq!(
            sha256_hex(b"abc"),
            "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
        );
    }

    #[test]
    fn nwce_export_import_roundtrip_and_tamper_rejection() {
        let tmp_dir =
            std::env::temp_dir().join(format!("windchime_nwce_test_{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&tmp_dir);
        std::fs::create_dir_all(&tmp_dir).unwrap();

        let src_avatar = tmp_dir.join("avatar.png");
        let avatar_bytes = b"\x89PNG\r\n\x1a\nFAKE_AVATAR_DATA_12345";
        std::fs::write(&src_avatar, avatar_bytes).unwrap();
        let backup_file = tmp_dir.join("backup.nwce");

        // Prepare source DB
        let mut conn = Connection::open_in_memory().unwrap();
        init_database(&mut conn).unwrap();
        set_kv(&conn, "ui.active_color", "#14B8A6", 100).unwrap();
        set_kv(&conn, "ui.note", "line1\nline2\t\\slash", 100).unwrap();
        set_kv(&conn, "ui.theme_mode", "fluid_ui", 100).unwrap();

        let t1 = upsert_track(&conn, &sample_track("/music/one.flac", "One", "fp_1")).unwrap();
        let t2 = upsert_track(&conn, &sample_track("/music/two.flac", "Two", "fp_2")).unwrap();
        assert_eq!(toggle_favorite(&conn, t1, 200).unwrap(), Some(true));

        let pl = create_internal_playlist(&conn, "Favorites\tMix", 300).unwrap();
        add_track_to_playlist(&conn, pl.id, t1, 301).unwrap();
        add_track_to_playlist(&conn, pl.id, t2, 302).unwrap();

        let export_report = export_nwce_backup(&conn, &backup_file, Some(&src_avatar)).unwrap();
        assert_eq!(export_report.favorites_count, 1);
        assert_eq!(export_report.playlists_count, 1);
        assert_eq!(export_report.matched_playlist_tracks, 2);
        assert!(export_report.has_avatar);

        // Prepare fresh destination DB with the same tracks + an external `.m3u` playlist
        let mut dst_conn = Connection::open_in_memory().unwrap();
        init_database(&mut dst_conn).unwrap();
        upsert_track(&dst_conn, &sample_track("/music/one.flac", "One", "fp_1")).unwrap();
        upsert_track(&dst_conn, &sample_track("/music/two.flac", "Two", "fp_2")).unwrap();
        dst_conn
            .execute(
                "INSERT INTO playlists (name, sort_key, kind, source_path, parent_dir)
                 VALUES ('External M3U', 'external', 'external', '/music/ext.m3u', '/music')",
                [],
            )
            .unwrap();

        let avatar_out_dir = tmp_dir.join("restored_avatar");
        let import_report =
            import_nwce_backup(&mut dst_conn, &backup_file, Some(&avatar_out_dir), 500).unwrap();
        assert_eq!(import_report.favorites_count, 1);
        assert_eq!(import_report.playlists_count, 1);
        assert_eq!(import_report.matched_playlist_tracks, 2);
        assert!(import_report.has_avatar);

        let kv_map: std::collections::HashMap<String, String> =
            list_kv(&dst_conn).unwrap().into_iter().collect();
        assert_eq!(
            kv_map.get("ui.active_color").map(String::as_str),
            Some("#14B8A6")
        );
        assert_eq!(
            kv_map.get("ui.note").map(String::as_str),
            Some("line1\nline2\t\\slash")
        );

        let restored_playlists = list_playlists(&dst_conn).unwrap();
        assert_eq!(restored_playlists.len(), 2);
        assert!(restored_playlists
            .iter()
            .any(|p| p.name == "External M3U" && p.kind == crate::dao::PlaylistKind::External));
        assert!(restored_playlists.iter().any(|p| p.name == "Favorites\tMix"
            && p.kind == crate::dao::PlaylistKind::Internal
            && p.track_count == 2));

        let fav_count: i64 = dst_conn
            .query_row("SELECT COUNT(*) FROM favorites", [], |row| row.get(0))
            .unwrap();
        assert_eq!(fav_count, 1);

        let restored_path = import_report.restored_avatar_path.unwrap();
        assert_eq!(std::fs::read(&restored_path).unwrap(), avatar_bytes);

        // Tamper test: flip a byte inside payload -> MUST fail with InvalidBackup
        let mut tampered = std::fs::read_to_string(&backup_file).unwrap();
        tampered = tampered.replace("#14B8A6", "#000000");
        let tampered_file = tmp_dir.join("tampered.nwce");
        std::fs::write(&tampered_file, tampered).unwrap();
        let err = import_nwce_backup(&mut dst_conn, &tampered_file, None, 600).unwrap_err();
        assert!(matches!(err, LibraryError::InvalidBackup(_)));

        let _ = std::fs::remove_dir_all(&tmp_dir);
    }
}
