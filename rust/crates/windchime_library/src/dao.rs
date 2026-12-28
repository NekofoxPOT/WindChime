//! Strongly-typed SQLite DAO operations for WindChime (铃音) media library:
//! covers, tracks, multi-value artists, paginated track/group queries, D7 search,
//! fingerprint-bound favorites, playlists, and pruned folder listings.

use std::collections::{BTreeMap, BTreeSet, HashMap};

use rusqlite::{params, Connection, OptionalExtension};
use windchime_metadata::{classify_quality, split_artists, AudioFormat, QualityBadge};
use windchime_visual::COVER_LIGHT_LUMA_THRESHOLD;

use crate::sort_key::compute_sort_key;
use crate::{LibraryError, LibraryRoot, LibraryRootKind};

/// Normalized cover art cache record persisted in `covers`.
#[derive(Debug, Clone, PartialEq)]
pub struct CoverRecord {
    pub cover_hash: String,
    pub thumb_path: String,
    pub medium_path: String,
    pub avg_light: u8,
    pub is_light: bool,
    pub is_high_contrast: bool,
    pub luma_std: f32,
    pub top_luma: u8,
    pub bottom_luma: u8,
    pub primary_color_argb: u32,
    pub dominant_colors_argb: [u32; 3],
}

/// Input payload used to upsert a scanned/imported track into SQLite.
#[derive(Debug, Clone)]
pub struct UpsertTrackInput {
    pub path: String,
    pub source_type: String,
    pub root_dir: String,
    pub parent_dir: String,
    pub file_name: String,
    pub file_size: i64,
    pub mtime_ms: i64,
    pub inode: Option<i64>,
    pub content_fingerprint: String,
    pub format: AudioFormat,
    pub codec: String,
    pub channels: u16,
    pub sample_rate_hz: u32,
    pub bit_depth: u16,
    pub bitrate_bps: u32,
    pub duration_ms: u64,
    pub title: String,
    pub artist_display: String,
    pub explicit_artists: Vec<String>,
    pub album_name: String,
    pub album_artist: String,
    pub genre: String,
    pub track_number: Option<u32>,
    pub disc_number: Option<u32>,
    pub year: Option<i32>,
    pub cover_hash: Option<String>,
    pub has_embedded_lyrics: bool,
    pub last_seen_gen: i64,
    pub added_at_ms: i64,
}

/// Compact row returned by paginated track queries & search.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct TrackSummaryRow {
    pub id: i64,
    pub title: String,
    pub artist_display: String,
    pub album_name: String,
    pub format: AudioFormat,
    pub quality_badge: QualityBadge,
    pub sample_rate_hz: u32,
    pub bit_depth: u16,
    pub bitrate_bps: u32,
    pub duration_ms: u64,
    pub is_favorite: bool,
    pub thumb_cover_path: Option<String>,
}

/// Compact row for playback queue pagination (supports 1k/10k/1M-track queues without OOM).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct QueueItemRow {
    pub track_id: i64,
    pub title: String,
    pub artist_display: String,
    pub duration_ms: u64,
    pub quality_badge: QualityBadge,
    pub sample_rate_hz: u32,
    pub bit_depth: u16,
    pub bitrate_bps: u32,
    pub thumb_cover_path: Option<String>,
}

/// Full metadata row returned by `get_track_detail`.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct TrackDetailRow {
    pub id: i64,
    pub path: String,
    pub file_name: String,
    pub file_size: u64,
    pub content_fingerprint: String,
    pub title: String,
    pub artist_display: String,
    pub artists: Vec<String>,
    pub album_name: String,
    pub album_artist: String,
    pub genre: String,
    pub format: AudioFormat,
    pub codec: String,
    pub quality_badge: QualityBadge,
    pub channels: u16,
    pub sample_rate_hz: u32,
    pub bit_depth: u16,
    pub bitrate_bps: u32,
    pub duration_ms: u64,
    pub track_number: Option<u32>,
    pub disc_number: Option<u32>,
    pub year: Option<i32>,
    pub is_favorite: bool,
    pub play_count: u64,
    pub cover_hash: Option<String>,
    pub thumb_cover_path: Option<String>,
    pub medium_cover_path: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct TrackPage {
    pub items: Vec<TrackSummaryRow>,
    pub total_count: u32,
    pub offset: u32,
    pub has_more: bool,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum TrackFilter {
    All,
    Favorites,
    HiRes,
    Dsd,
    External,
    ByArtist(i64),
    ByAlbum(String),
    ByAlbumArtist(String),
    ByGenre(String),
    ByPlaylist(i64),
    ByFolder(String),
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum GroupKind {
    Artist,
    Album,
    AlbumArtist,
    Genre,
    Playlist,
    Folder,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct GroupSummaryRow {
    pub id: String,
    pub title: String,
    pub subtitle: Option<String>,
    pub track_count: u32,
    pub thumb_cover_path: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct GroupPage {
    pub items: Vec<GroupSummaryRow>,
    pub total_count: u32,
    pub offset: u32,
    pub has_more: bool,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct FolderEntryRow {
    pub path: String,
    pub name: String,
    pub track_count: u32,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct FolderPlaylistRow {
    pub playlist_id: i64,
    pub name: String,
    pub source_path: String,
    pub track_count: u32,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct FolderListing {
    pub current_path: Option<String>,
    pub folders: Vec<FolderEntryRow>,
    pub playlists: Vec<FolderPlaylistRow>,
    pub tracks: Vec<TrackSummaryRow>,
}

/// Origin category isolating user-managed internal playlists from scanned `.m3u` files (D16).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum PlaylistKind {
    Internal,
    External,
}

impl PlaylistKind {
    pub const fn as_str(&self) -> &'static str {
        match self {
            Self::Internal => "internal",
            Self::External => "external",
        }
    }

    pub fn parse(raw: &str) -> Self {
        match raw {
            "internal" => Self::Internal,
            _ => Self::External,
        }
    }
}

/// Summary row representing either an internal or external playlist.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct PlaylistSummaryRow {
    pub id: i64,
    pub name: String,
    pub kind: PlaylistKind,
    pub source_label: Option<String>,
    pub source_path: Option<String>,
    pub track_count: u32,
    pub updated_at_ms: i64,
    pub cover_paths: Vec<String>,
}

// ============================================================================
// Library roots & KV
// ============================================================================

/// Registers (or updates display metadata for) a local music root folder (D9).
pub fn upsert_library_root(
    conn: &Connection,
    path: &str,
    display_name: &str,
    kind: LibraryRootKind,
    added_at_ms: i64,
) -> Result<i64, LibraryError> {
    let normalized = normalize_dir_path(path);
    conn.execute(
        "INSERT INTO library_roots (path, display_name, kind, enabled, added_at_ms)
         VALUES (?1, ?2, ?3, 1, ?4)
         ON CONFLICT(path) DO UPDATE SET
             display_name = excluded.display_name,
             kind = excluded.kind,
             enabled = 1",
        params![normalized, display_name, kind.as_str(), added_at_ms],
    )?;
    let id: i64 = conn.query_row(
        "SELECT id FROM library_roots WHERE path = ?1",
        params![normalized],
        |row| row.get(0),
    )?;
    Ok(id)
}

/// Lists all configured local music root folders in insertion order.
pub fn list_library_roots(conn: &Connection) -> Result<Vec<LibraryRoot>, LibraryError> {
    let mut stmt = conn.prepare(
        "SELECT id, path, display_name, kind, enabled, added_at_ms
         FROM library_roots
         ORDER BY id ASC",
    )?;
    let rows = stmt.query_map([], |row| {
        let kind_str: String = row.get(3)?;
        let enabled_int: i64 = row.get(4)?;
        Ok(LibraryRoot {
            id: row.get(0)?,
            path: row.get(1)?,
            display_name: row.get(2)?,
            kind: LibraryRootKind::parse(&kind_str),
            enabled: enabled_int != 0,
            added_at_ms: row.get(5)?,
        })
    })?;

    let mut out = Vec::new();
    for row in rows {
        out.push(row?);
    }
    Ok(out)
}

/// Aggregated library root folder statistics for rich Folder Manager detail cards (W38).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct LibraryRootStatsRow {
    pub id: i64,
    pub path: String,
    pub display_name: String,
    pub kind: LibraryRootKind,
    pub enabled: bool,
    pub added_at_ms: i64,
    pub track_count: u32,
    pub external_playlist_count: u32,
    pub total_size_bytes: u64,
}

/// Lists all configured local music root folders with aggregated track count,
/// external playlist count, and total audio byte size.
pub fn list_library_root_stats(
    conn: &Connection,
) -> Result<Vec<LibraryRootStatsRow>, LibraryError> {
    let roots = list_library_roots(conn)?;
    let mut out = Vec::with_capacity(roots.len());
    for root in roots {
        let norm_root = normalize_dir_path(&root.path);
        let like_prefix = format!("{norm_root}/%");
        let (track_count, total_size_bytes): (i64, i64) = conn.query_row(
            "SELECT COUNT(*), COALESCE(SUM(file_size), 0)
             FROM tracks
             WHERE root_dir = ?1",
            params![norm_root],
            |row| Ok((row.get(0)?, row.get(1)?)),
        )?;
        let external_playlist_count: i64 = conn.query_row(
            "SELECT COUNT(*)
             FROM playlists
             WHERE kind = 'external'
               AND (
                   parent_dir = ?1
                   OR parent_dir LIKE ?2
                   OR source_path LIKE ?2
               )",
            params![norm_root, like_prefix],
            |row| row.get(0),
        )?;
        out.push(LibraryRootStatsRow {
            id: root.id,
            path: root.path,
            display_name: root.display_name,
            kind: root.kind,
            enabled: root.enabled,
            added_at_ms: root.added_at_ms,
            track_count: track_count.max(0) as u32,
            external_playlist_count: external_playlist_count.max(0) as u32,
            total_size_bytes: total_size_bytes.max(0) as u64,
        });
    }
    Ok(out)
}

pub fn set_library_root_enabled(
    conn: &Connection,
    root_id: i64,
    enabled: bool,
) -> Result<bool, LibraryError> {
    let changed = conn.execute(
        "UPDATE library_roots SET enabled = ?1 WHERE id = ?2",
        params![if enabled { 1 } else { 0 }, root_id],
    )?;
    Ok(changed > 0)
}

pub fn remove_library_root(conn: &Connection, root_id: i64) -> Result<bool, LibraryError> {
    let root_path: Option<String> = conn
        .query_row(
            "SELECT path FROM library_roots WHERE id = ?1",
            params![root_id],
            |row| row.get(0),
        )
        .optional()?;
    let Some(path) = root_path else {
        return Ok(false);
    };
    let norm_root = normalize_dir_path(&path);
    conn.execute("DELETE FROM tracks WHERE root_dir = ?1", params![norm_root])?;
    let like_prefix = format!("{norm_root}/%");
    conn.execute(
        "DELETE FROM playlists WHERE kind = 'external' AND source_path IS NOT NULL AND (source_path = ?1 OR source_path LIKE ?2)",
        params![norm_root, like_prefix],
    )?;
    let changed = conn.execute("DELETE FROM library_roots WHERE id = ?1", params![root_id])?;
    Ok(changed > 0)
}

pub fn get_kv(conn: &Connection, key: &str) -> Result<Option<String>, LibraryError> {
    conn.query_row(
        "SELECT value FROM app_kv WHERE key = ?1",
        params![key],
        |row| row.get(0),
    )
    .optional()
    .map_err(LibraryError::from)
}

pub fn set_kv(
    conn: &Connection,
    key: &str,
    value: &str,
    updated_at: i64,
) -> Result<(), LibraryError> {
    conn.execute(
        "INSERT INTO app_kv (key, value, updated_at)
         VALUES (?1, ?2, ?3)
         ON CONFLICT(key) DO UPDATE SET
             value = excluded.value,
             updated_at = excluded.updated_at",
        params![key, value, updated_at],
    )?;
    Ok(())
}

pub fn list_kv(conn: &Connection) -> Result<Vec<(String, String)>, LibraryError> {
    let mut stmt = conn.prepare("SELECT key, value FROM app_kv ORDER BY key ASC")?;
    let rows = stmt.query_map([], |row| {
        Ok((row.get::<_, String>(0)?, row.get::<_, String>(1)?))
    })?;
    let mut out = Vec::new();
    for row in rows {
        out.push(row?);
    }
    Ok(out)
}

// ============================================================================
// Covers
// ============================================================================

pub fn upsert_cover(conn: &Connection, cover: &CoverRecord) -> Result<(), LibraryError> {
    conn.execute(
        "INSERT INTO covers (
             cover_hash, thumb_path, medium_path, avg_light,
             primary_color_argb, dominant_1_argb, dominant_2_argb, dominant_3_argb,
             is_high_contrast, luma_std, top_luma, bottom_luma
         ) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11, ?12)
         ON CONFLICT(cover_hash) DO UPDATE SET
             thumb_path = excluded.thumb_path,
             medium_path = excluded.medium_path,
             avg_light = excluded.avg_light,
             primary_color_argb = excluded.primary_color_argb,
             dominant_1_argb = excluded.dominant_1_argb,
             dominant_2_argb = excluded.dominant_2_argb,
             dominant_3_argb = excluded.dominant_3_argb,
             is_high_contrast = excluded.is_high_contrast,
             luma_std = excluded.luma_std,
             top_luma = excluded.top_luma,
             bottom_luma = excluded.bottom_luma",
        params![
            cover.cover_hash,
            cover.thumb_path,
            cover.medium_path,
            i64::from(cover.avg_light),
            i64::from(cover.primary_color_argb),
            i64::from(cover.dominant_colors_argb[0]),
            i64::from(cover.dominant_colors_argb[1]),
            i64::from(cover.dominant_colors_argb[2]),
            i64::from(cover.is_high_contrast),
            f64::from(cover.luma_std),
            i64::from(cover.top_luma),
            i64::from(cover.bottom_luma),
        ],
    )?;
    Ok(())
}

pub fn get_cover(conn: &Connection, cover_hash: &str) -> Result<Option<CoverRecord>, LibraryError> {
    conn.query_row(
        "SELECT cover_hash, thumb_path, medium_path, avg_light,
                primary_color_argb, dominant_1_argb, dominant_2_argb, dominant_3_argb,
                is_high_contrast, luma_std, top_luma, bottom_luma
         FROM covers
         WHERE cover_hash = ?1",
        params![cover_hash],
        |row| {
            let avg_light = row.get::<_, i64>(3)?.clamp(0, 255) as u8;
            Ok(CoverRecord {
                cover_hash: row.get(0)?,
                thumb_path: row.get(1)?,
                medium_path: row.get(2)?,
                avg_light,
                is_light: avg_light > COVER_LIGHT_LUMA_THRESHOLD,
                primary_color_argb: row.get::<_, i64>(4)? as u32,
                dominant_colors_argb: [
                    row.get::<_, i64>(5)? as u32,
                    row.get::<_, i64>(6)? as u32,
                    row.get::<_, i64>(7)? as u32,
                ],
                is_high_contrast: row.get::<_, i64>(8)? != 0,
                luma_std: row.get::<_, f64>(9)? as f32,
                top_luma: row.get::<_, i64>(10)?.clamp(0, 255) as u8,
                bottom_luma: row.get::<_, i64>(11)?.clamp(0, 255) as u8,
            })
        },
    )
    .optional()
    .map_err(LibraryError::from)
}

// ============================================================================
// Tracks & Multi-Value Artists
// ============================================================================

/// Upserts a single track along with its split artist relations, and refreshes
/// any fingerprint-bound favorite link (`favorites.last_track_id`).
pub fn upsert_track(conn: &Connection, input: &UpsertTrackInput) -> Result<i64, LibraryError> {
    let normalized_path = normalize_file_path(&input.path);
    let normalized_root = normalize_dir_path(&input.root_dir);
    let normalized_parent = normalize_dir_path(&input.parent_dir);

    let file_stem = strip_extension(&input.file_name);
    let title_owned = resolve_display_title(&input.title, &file_stem);
    let title = title_owned.as_str();
    let artist_display = if input.artist_display.trim().is_empty() {
        "未知歌手"
    } else {
        input.artist_display.trim()
    };
    let album_name = if input.album_name.trim().is_empty() {
        "未知专辑"
    } else {
        input.album_name.trim()
    };
    let album_artist = if input.album_artist.trim().is_empty() {
        "未知专辑作家"
    } else {
        input.album_artist.trim()
    };
    let genre = if input.genre.trim().is_empty() {
        "未知流派"
    } else {
        input.genre.trim()
    };

    let badge = classify_quality(input.format, input.sample_rate_hz, input.bit_depth);
    let is_dsd = i64::from(input.format.is_dsd());
    let is_lossless = i64::from(input.format.is_lossless());
    let is_hires = i64::from(matches!(badge, QualityBadge::HiRes | QualityBadge::Dsd));

    let title_sort_key = compute_sort_key(title);
    let album_sort_key = compute_sort_key(album_name);
    let album_artist_sort_key = compute_sort_key(album_artist);
    let genre_sort_key = compute_sort_key(genre);

    conn.execute(
        "INSERT INTO tracks (
             path, source_type, root_dir, parent_dir, file_name,
             file_size, mtime_ms, inode, content_fingerprint,
             format, codec, channels, sample_rate, bit_depth, bitrate_bps, duration_ms,
             is_lossless, is_hires, is_dsd,
             title, title_sort_key, artist_display,
             album_name, album_sort_key,
             album_artist, album_artist_sort_key,
             genre, genre_sort_key,
             track_number, disc_number, year, cover_hash,
             has_embedded_lyrics, last_seen_gen, added_at_ms
         ) VALUES (
             ?1, ?2, ?3, ?4, ?5,
             ?6, ?7, ?8, ?9,
             ?10, ?11, ?12, ?13, ?14, ?15, ?16,
             ?17, ?18, ?19,
             ?20, ?21, ?22,
             ?23, ?24,
             ?25, ?26,
             ?27, ?28,
             ?29, ?30, ?31, ?32,
             ?33, ?34, ?35
         )
         ON CONFLICT(path) DO UPDATE SET
             source_type = excluded.source_type,
             root_dir = excluded.root_dir,
             parent_dir = excluded.parent_dir,
             file_name = excluded.file_name,
             file_size = excluded.file_size,
             mtime_ms = excluded.mtime_ms,
             inode = excluded.inode,
             content_fingerprint = excluded.content_fingerprint,
             format = excluded.format,
             codec = excluded.codec,
             channels = excluded.channels,
             sample_rate = excluded.sample_rate,
             bit_depth = excluded.bit_depth,
             bitrate_bps = excluded.bitrate_bps,
             duration_ms = excluded.duration_ms,
             is_lossless = excluded.is_lossless,
             is_hires = excluded.is_hires,
             is_dsd = excluded.is_dsd,
             title = excluded.title,
             title_sort_key = excluded.title_sort_key,
             artist_display = excluded.artist_display,
             album_name = excluded.album_name,
             album_sort_key = excluded.album_sort_key,
             album_artist = excluded.album_artist,
             album_artist_sort_key = excluded.album_artist_sort_key,
             genre = excluded.genre,
             genre_sort_key = excluded.genre_sort_key,
             track_number = excluded.track_number,
             disc_number = excluded.disc_number,
             year = excluded.year,
             cover_hash = excluded.cover_hash,
             has_embedded_lyrics = excluded.has_embedded_lyrics,
             last_seen_gen = excluded.last_seen_gen",
        params![
            normalized_path,
            input.source_type,
            normalized_root,
            normalized_parent,
            input.file_name,
            input.file_size,
            input.mtime_ms,
            input.inode,
            input.content_fingerprint,
            input.format.as_str(),
            input.codec,
            i64::from(input.channels),
            i64::from(input.sample_rate_hz),
            i64::from(input.bit_depth),
            i64::from(input.bitrate_bps),
            input.duration_ms as i64,
            is_lossless,
            is_hires,
            is_dsd,
            title,
            title_sort_key,
            artist_display,
            album_name,
            album_sort_key,
            album_artist,
            album_artist_sort_key,
            genre,
            genre_sort_key,
            input.track_number.map(i64::from),
            input.disc_number.map(i64::from),
            input.year.map(i64::from),
            input.cover_hash,
            i64::from(input.has_embedded_lyrics),
            input.last_seen_gen,
            input.added_at_ms,
        ],
    )?;

    let track_id: i64 = conn.query_row(
        "SELECT id FROM tracks WHERE path = ?1",
        params![normalized_path],
        |row| row.get(0),
    )?;

    // Refresh normalized multi-value artist links
    conn.execute(
        "DELETE FROM track_artists WHERE track_id = ?1",
        params![track_id],
    )?;
    let artists = if input.explicit_artists.is_empty() {
        split_artists(artist_display, &[])
    } else {
        input.explicit_artists.clone()
    };
    for artist_name in artists {
        let sort_key = compute_sort_key(&artist_name);
        conn.execute(
            "INSERT INTO artists (name, sort_key, cover_hash)
             VALUES (?1, ?2, ?3)
             ON CONFLICT(name) DO UPDATE SET
                 cover_hash = COALESCE(artists.cover_hash, excluded.cover_hash)",
            params![artist_name, sort_key, input.cover_hash],
        )?;
        let artist_id: i64 = conn.query_row(
            "SELECT id FROM artists WHERE name = ?1",
            params![artist_name],
            |row| row.get(0),
        )?;
        conn.execute(
            "INSERT OR IGNORE INTO track_artists (track_id, artist_id, role)
             VALUES (?1, ?2, 'artist')",
            params![track_id, artist_id],
        )?;
    }

    // Relink existing favorite if this track matches by content fingerprint (survives rename/move!)
    conn.execute(
        "UPDATE favorites
         SET last_track_id = ?1, fallback_path = ?2
         WHERE content_fingerprint = ?3",
        params![track_id, normalized_path, input.content_fingerprint],
    )?;

    Ok(track_id)
}

// ============================================================================
// Paginated Queries, Search (D7), Favorites & Folder Tree
// ============================================================================

fn clamp_limit(limit: u32) -> u32 {
    if limit == 0 {
        50
    } else {
        limit.min(500)
    }
}

fn strip_extension(raw: &str) -> String {
    let base = raw.rsplit(['/', '\\']).next().unwrap_or(raw).trim();
    match base.rfind('.') {
        Some(dot) if dot > 0 => base[..dot].to_string(),
        _ => base.to_string(),
    }
}

fn resolve_display_title(raw_title: &str, raw_file_name: &str) -> String {
    let cleaned = raw_title.trim_matches(|c: char| c.is_whitespace() || c == '\0');
    let is_placeholder = cleaned.is_empty()
        || matches!(cleaned, "未知歌曲" | "未知歌名" | "未知标题" | "未知曲目")
        || cleaned.eq_ignore_ascii_case("unknown")
        || cleaned.eq_ignore_ascii_case("unknown title");
    if is_placeholder {
        let stem = strip_extension(raw_file_name);
        if !stem.is_empty() {
            return stem;
        }
    }
    cleaned.to_string()
}

fn map_track_summary(row: &rusqlite::Row<'_>) -> rusqlite::Result<TrackSummaryRow> {
    let raw_title: String = row.get(1)?;
    let raw_file_name: String = row.get(11)?;
    let format_str: String = row.get(4)?;
    let format = AudioFormat::from_extension(&format_str);
    let sample_rate_hz = row.get::<_, i64>(5)?.max(0) as u32;
    let bit_depth = row.get::<_, i64>(6)?.max(0) as u16;
    let bitrate_bps = row.get::<_, i64>(7)?.max(0) as u32;
    let duration_ms = row.get::<_, i64>(8)?.max(0) as u64;
    let is_favorite = row.get::<_, i64>(9)? != 0;
    let thumb_cover_path: Option<String> = row.get(10)?;

    Ok(TrackSummaryRow {
        id: row.get(0)?,
        title: resolve_display_title(&raw_title, &raw_file_name),
        artist_display: row.get(2)?,
        album_name: row.get(3)?,
        format,
        quality_badge: classify_quality(format, sample_rate_hz, bit_depth),
        sample_rate_hz,
        bit_depth,
        bitrate_bps,
        duration_ms,
        is_favorite,
        thumb_cover_path,
    })
}

const TRACK_SUMMARY_SELECT: &str = r#"
SELECT t.id, t.title, t.artist_display, t.album_name, t.format,
       t.sample_rate, t.bit_depth, t.bitrate_bps, t.duration_ms,
       CASE WHEN f.content_fingerprint IS NOT NULL THEN 1 ELSE 0 END AS is_fav,
       c.thumb_path, t.file_name
FROM tracks t
LEFT JOIN favorites f ON f.content_fingerprint = t.content_fingerprint
LEFT JOIN covers c ON c.cover_hash = t.cover_hash
"#;

pub fn query_tracks(
    conn: &Connection,
    filter: &TrackFilter,
    offset: u32,
    limit: u32,
) -> Result<TrackPage, LibraryError> {
    let limit = clamp_limit(limit);
    let (total_count, items) = match filter {
        TrackFilter::All => {
            let total: i64 = conn.query_row("SELECT COUNT(*) FROM tracks", [], |r| r.get(0))?;
            let sql = format!(
                "{TRACK_SUMMARY_SELECT} ORDER BY t.title_sort_key ASC, t.id ASC LIMIT ?1 OFFSET ?2"
            );
            let mut stmt = conn.prepare(&sql)?;
            let rows = stmt.query_map(
                params![i64::from(limit), i64::from(offset)],
                map_track_summary,
            )?;
            (total as u32, collect_rows(rows)?)
        }
        TrackFilter::Favorites => {
            let total: i64 = conn.query_row(
                "SELECT COUNT(*) FROM tracks t
                 INNER JOIN favorites f ON f.content_fingerprint = t.content_fingerprint",
                [],
                |r| r.get(0),
            )?;
            let sql = "SELECT t.id, t.title, t.artist_display, t.album_name, t.format,
                              t.sample_rate, t.bit_depth, t.bitrate_bps, t.duration_ms,
                              1 AS is_fav, c.thumb_path, t.file_name
                       FROM tracks t
                       INNER JOIN favorites f ON f.content_fingerprint = t.content_fingerprint
                       LEFT JOIN covers c ON c.cover_hash = t.cover_hash
                       ORDER BY f.created_at_ms DESC, t.title_sort_key ASC
                       LIMIT ?1 OFFSET ?2";
            let mut stmt = conn.prepare(sql)?;
            let rows = stmt.query_map(
                params![i64::from(limit), i64::from(offset)],
                map_track_summary,
            )?;
            (total as u32, collect_rows(rows)?)
        }
        TrackFilter::HiRes => {
            let total: i64 =
                conn.query_row("SELECT COUNT(*) FROM tracks WHERE is_hires = 1", [], |r| {
                    r.get(0)
                })?;
            let sql = format!(
                "{TRACK_SUMMARY_SELECT} WHERE t.is_hires = 1 ORDER BY t.title_sort_key ASC, t.id ASC LIMIT ?1 OFFSET ?2"
            );
            let mut stmt = conn.prepare(&sql)?;
            let rows = stmt.query_map(
                params![i64::from(limit), i64::from(offset)],
                map_track_summary,
            )?;
            (total as u32, collect_rows(rows)?)
        }
        TrackFilter::Dsd => {
            let total: i64 =
                conn.query_row("SELECT COUNT(*) FROM tracks WHERE is_dsd = 1", [], |r| {
                    r.get(0)
                })?;
            let sql = format!(
                "{TRACK_SUMMARY_SELECT} WHERE t.is_dsd = 1 ORDER BY t.title_sort_key ASC, t.id ASC LIMIT ?1 OFFSET ?2"
            );
            let mut stmt = conn.prepare(&sql)?;
            let rows = stmt.query_map(
                params![i64::from(limit), i64::from(offset)],
                map_track_summary,
            )?;
            (total as u32, collect_rows(rows)?)
        }
        TrackFilter::External => {
            let total: i64 = conn.query_row(
                "SELECT COUNT(*) FROM tracks WHERE source_type = 'external'",
                [],
                |r| r.get(0),
            )?;
            let sql = format!(
                "{TRACK_SUMMARY_SELECT} WHERE t.source_type = 'external' ORDER BY t.title_sort_key ASC, t.id ASC LIMIT ?1 OFFSET ?2"
            );
            let mut stmt = conn.prepare(&sql)?;
            let rows = stmt.query_map(
                params![i64::from(limit), i64::from(offset)],
                map_track_summary,
            )?;
            (total as u32, collect_rows(rows)?)
        }
        TrackFilter::ByArtist(artist_id) => {
            let total: i64 = conn.query_row(
                "SELECT COUNT(*) FROM track_artists WHERE artist_id = ?1 AND role = 'artist'",
                params![artist_id],
                |r| r.get(0),
            )?;
            let sql = "SELECT t.id, t.title, t.artist_display, t.album_name, t.format,
                              t.sample_rate, t.bit_depth, t.bitrate_bps, t.duration_ms,
                              CASE WHEN f.content_fingerprint IS NOT NULL THEN 1 ELSE 0 END AS is_fav,
                              c.thumb_path, t.file_name
                       FROM track_artists ta
                       INNER JOIN tracks t ON t.id = ta.track_id
                       LEFT JOIN favorites f ON f.content_fingerprint = t.content_fingerprint
                       LEFT JOIN covers c ON c.cover_hash = t.cover_hash
                       WHERE ta.artist_id = ?1 AND ta.role = 'artist'
                       ORDER BY t.title_sort_key ASC, t.id ASC
                       LIMIT ?2 OFFSET ?3";
            let mut stmt = conn.prepare(sql)?;
            let rows = stmt.query_map(
                params![artist_id, i64::from(limit), i64::from(offset)],
                map_track_summary,
            )?;
            (total as u32, collect_rows(rows)?)
        }
        TrackFilter::ByAlbum(album_name) => {
            let total: i64 = conn.query_row(
                "SELECT COUNT(*) FROM tracks WHERE album_name = ?1",
                params![album_name],
                |r| r.get(0),
            )?;
            let sql = format!(
                "{TRACK_SUMMARY_SELECT}
                 WHERE t.album_name = ?1
                 ORDER BY COALESCE(t.disc_number, 0) ASC, COALESCE(t.track_number, 0) ASC, t.title_sort_key ASC, t.id ASC
                 LIMIT ?2 OFFSET ?3"
            );
            let mut stmt = conn.prepare(&sql)?;
            let rows = stmt.query_map(
                params![album_name, i64::from(limit), i64::from(offset)],
                map_track_summary,
            )?;
            (total as u32, collect_rows(rows)?)
        }
        TrackFilter::ByAlbumArtist(album_artist) => {
            let total: i64 = conn.query_row(
                "SELECT COUNT(*) FROM tracks WHERE album_artist = ?1",
                params![album_artist],
                |r| r.get(0),
            )?;
            let sql = format!(
                "{TRACK_SUMMARY_SELECT}
                 WHERE t.album_artist = ?1
                 ORDER BY t.album_sort_key ASC, COALESCE(t.disc_number, 0) ASC, COALESCE(t.track_number, 0) ASC, t.title_sort_key ASC
                 LIMIT ?2 OFFSET ?3"
            );
            let mut stmt = conn.prepare(&sql)?;
            let rows = stmt.query_map(
                params![album_artist, i64::from(limit), i64::from(offset)],
                map_track_summary,
            )?;
            (total as u32, collect_rows(rows)?)
        }
        TrackFilter::ByGenre(genre) => {
            let total: i64 = conn.query_row(
                "SELECT COUNT(*) FROM tracks WHERE genre = ?1",
                params![genre],
                |r| r.get(0),
            )?;
            let sql = format!(
                "{TRACK_SUMMARY_SELECT}
                 WHERE t.genre = ?1
                 ORDER BY t.title_sort_key ASC, t.id ASC
                 LIMIT ?2 OFFSET ?3"
            );
            let mut stmt = conn.prepare(&sql)?;
            let rows = stmt.query_map(
                params![genre, i64::from(limit), i64::from(offset)],
                map_track_summary,
            )?;
            (total as u32, collect_rows(rows)?)
        }
        TrackFilter::ByPlaylist(playlist_id) => {
            let total: i64 = conn.query_row(
                "SELECT COUNT(*) FROM playlist_tracks WHERE playlist_id = ?1",
                params![playlist_id],
                |r| r.get(0),
            )?;
            let sql = "SELECT t.id, t.title, t.artist_display, t.album_name, t.format,
                              t.sample_rate, t.bit_depth, t.bitrate_bps, t.duration_ms,
                              CASE WHEN f.content_fingerprint IS NOT NULL THEN 1 ELSE 0 END AS is_fav,
                              c.thumb_path, t.file_name
                       FROM playlist_tracks pt
                       INNER JOIN tracks t ON t.id = pt.track_id
                       LEFT JOIN favorites f ON f.content_fingerprint = t.content_fingerprint
                       LEFT JOIN covers c ON c.cover_hash = t.cover_hash
                       WHERE pt.playlist_id = ?1
                       ORDER BY pt.position ASC
                       LIMIT ?2 OFFSET ?3";
            let mut stmt = conn.prepare(sql)?;
            let rows = stmt.query_map(
                params![playlist_id, i64::from(limit), i64::from(offset)],
                map_track_summary,
            )?;
            (total as u32, collect_rows(rows)?)
        }
        TrackFilter::ByFolder(dir_path) => {
            let normalized = normalize_dir_path(dir_path);
            let total: i64 = conn.query_row(
                "SELECT COUNT(*) FROM tracks WHERE parent_dir = ?1",
                params![normalized],
                |r| r.get(0),
            )?;
            let sql = format!(
                "{TRACK_SUMMARY_SELECT}
                 WHERE t.parent_dir = ?1
                 ORDER BY t.title_sort_key ASC, t.id ASC
                 LIMIT ?2 OFFSET ?3"
            );
            let mut stmt = conn.prepare(&sql)?;
            let rows = stmt.query_map(
                params![normalized, i64::from(limit), i64::from(offset)],
                map_track_summary,
            )?;
            (total as u32, collect_rows(rows)?)
        }
    };

    let has_more = offset.saturating_add(items.len() as u32) < total_count;
    Ok(TrackPage {
        items,
        total_count,
        offset,
        has_more,
    })
}

/// Paginated SQL group pushdown (replaces loading full tables into memory).
pub fn query_groups(
    conn: &Connection,
    kind: GroupKind,
    offset: u32,
    limit: u32,
) -> Result<GroupPage, LibraryError> {
    let limit = clamp_limit(limit);
    let (total_count, items) = match kind {
        GroupKind::Artist => {
            let total: i64 = conn.query_row(
                "SELECT COUNT(*) FROM (
                     SELECT a.id FROM artists a
                     INNER JOIN track_artists ta ON ta.artist_id = a.id AND ta.role = 'artist'
                     GROUP BY a.id
                 )",
                [],
                |r| r.get(0),
            )?;
            let mut stmt = conn.prepare(
                "SELECT CAST(a.id AS TEXT), a.name, NULL, COUNT(ta.track_id), c.thumb_path
                 FROM artists a
                 INNER JOIN track_artists ta ON ta.artist_id = a.id AND ta.role = 'artist'
                 LEFT JOIN covers c ON c.cover_hash = a.cover_hash
                 GROUP BY a.id
                 ORDER BY a.sort_key ASC, a.id ASC
                 LIMIT ?1 OFFSET ?2",
            )?;
            let rows = stmt.query_map(
                params![i64::from(limit), i64::from(offset)],
                map_group_summary,
            )?;
            (total as u32, collect_rows(rows)?)
        }
        GroupKind::Album => {
            let total: i64 =
                conn.query_row("SELECT COUNT(DISTINCT album_name) FROM tracks", [], |r| {
                    r.get(0)
                })?;
            let mut stmt = conn.prepare(
                "SELECT t.album_name, t.album_name, MIN(t.album_artist), COUNT(*), MIN(c.thumb_path)
                 FROM tracks t
                 LEFT JOIN covers c ON c.cover_hash = t.cover_hash
                 GROUP BY t.album_name
                 ORDER BY MIN(t.album_sort_key) ASC
                 LIMIT ?1 OFFSET ?2",
            )?;
            let rows = stmt.query_map(
                params![i64::from(limit), i64::from(offset)],
                map_group_summary,
            )?;
            (total as u32, collect_rows(rows)?)
        }
        GroupKind::AlbumArtist => {
            let total: i64 =
                conn.query_row("SELECT COUNT(DISTINCT album_artist) FROM tracks", [], |r| {
                    r.get(0)
                })?;
            let mut stmt = conn.prepare(
                "SELECT t.album_artist, t.album_artist, NULL, COUNT(*), MIN(c.thumb_path)
                 FROM tracks t
                 LEFT JOIN covers c ON c.cover_hash = t.cover_hash
                 GROUP BY t.album_artist
                 ORDER BY MIN(t.album_artist_sort_key) ASC
                 LIMIT ?1 OFFSET ?2",
            )?;
            let rows = stmt.query_map(
                params![i64::from(limit), i64::from(offset)],
                map_group_summary,
            )?;
            (total as u32, collect_rows(rows)?)
        }
        GroupKind::Genre => {
            let total: i64 =
                conn.query_row("SELECT COUNT(DISTINCT genre) FROM tracks", [], |r| r.get(0))?;
            let mut stmt = conn.prepare(
                "SELECT t.genre, t.genre, NULL, COUNT(*), MIN(c.thumb_path)
                 FROM tracks t
                 LEFT JOIN covers c ON c.cover_hash = t.cover_hash
                 GROUP BY t.genre
                 ORDER BY MIN(t.genre_sort_key) ASC
                 LIMIT ?1 OFFSET ?2",
            )?;
            let rows = stmt.query_map(
                params![i64::from(limit), i64::from(offset)],
                map_group_summary,
            )?;
            (total as u32, collect_rows(rows)?)
        }
        GroupKind::Playlist => {
            let total: i64 = conn.query_row("SELECT COUNT(*) FROM playlists", [], |r| r.get(0))?;
            let mut stmt = conn.prepare(
                "SELECT CAST(p.id AS TEXT), p.name,
                        CASE WHEN p.parent_dir <> '' THEN p.parent_dir ELSE NULL END,
                        COUNT(pt.track_id), NULL
                 FROM playlists p
                 LEFT JOIN playlist_tracks pt ON pt.playlist_id = p.id
                 GROUP BY p.id
                 ORDER BY p.sort_key ASC, p.id ASC
                 LIMIT ?1 OFFSET ?2",
            )?;
            let rows = stmt.query_map(
                params![i64::from(limit), i64::from(offset)],
                map_group_summary,
            )?;
            (total as u32, collect_rows(rows)?)
        }
        GroupKind::Folder => {
            let total: i64 =
                conn.query_row("SELECT COUNT(DISTINCT parent_dir) FROM tracks", [], |r| {
                    r.get(0)
                })?;
            let mut stmt = conn.prepare(
                "SELECT t.parent_dir, t.parent_dir, NULL, COUNT(*), MIN(c.thumb_path)
                 FROM tracks t
                 LEFT JOIN covers c ON c.cover_hash = t.cover_hash
                 GROUP BY t.parent_dir
                 ORDER BY t.parent_dir ASC
                 LIMIT ?1 OFFSET ?2",
            )?;
            let rows = stmt.query_map(
                params![i64::from(limit), i64::from(offset)],
                map_group_summary,
            )?;
            (total as u32, collect_rows(rows)?)
        }
    };

    let has_more = offset.saturating_add(items.len() as u32) < total_count;
    Ok(GroupPage {
        items,
        total_count,
        offset,
        has_more,
    })
}

fn map_group_summary(row: &rusqlite::Row<'_>) -> rusqlite::Result<GroupSummaryRow> {
    Ok(GroupSummaryRow {
        id: row.get(0)?,
        title: row.get(1)?,
        subtitle: row.get(2)?,
        track_count: row.get::<_, i64>(3)?.max(0) as u32,
        thumb_cover_path: row.get(4)?,
    })
}

/// Minimal v1 single-field SQL `LIKE` search across title, artist, and album (D7).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct SearchGroupMatchRow {
    pub id: String,
    pub title: String,
    pub subtitle: Option<String>,
    pub track_count: u32,
    pub thumb_cover_path: Option<String>,
    pub first_track_id: Option<i64>,
    pub matched_tracks: Vec<TrackSummaryRow>,
}

/// Categorized search results returned to Library Page-0 ("负一屏") (W35 #5).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct GroupedSearchResult {
    pub query: String,
    pub tracks: Vec<TrackSummaryRow>,
    pub playlists: Vec<SearchGroupMatchRow>,
    pub albums: Vec<SearchGroupMatchRow>,
    pub artists: Vec<SearchGroupMatchRow>,
    pub album_artists: Vec<SearchGroupMatchRow>,
    pub genres: Vec<SearchGroupMatchRow>,
    pub folders: Vec<SearchGroupMatchRow>,
}

/// Bounded grouped search across tracks, playlists, albums, artists, album artists,
/// genres, and folders (W35 #5 / W40 #8: also matches groups containing matching tracks).
pub fn search_library_grouped(
    conn: &Connection,
    query: &str,
    limit_per_group: u32,
) -> Result<GroupedSearchResult, LibraryError> {
    let trimmed = query.trim();
    if trimmed.is_empty() {
        return Ok(GroupedSearchResult {
            query: String::new(),
            tracks: Vec::new(),
            playlists: Vec::new(),
            albums: Vec::new(),
            artists: Vec::new(),
            album_artists: Vec::new(),
            genres: Vec::new(),
            folders: Vec::new(),
        });
    }

    let limit = if limit_per_group == 0 {
        30
    } else {
        limit_per_group.min(100)
    };
    let escaped = trimmed
        .replace('\\', "\\\\")
        .replace('%', "\\%")
        .replace('_', "\\_");
    let pattern = format!("%{escaped}%");
    let limit_i64 = i64::from(limit);
    let per_group_track_cap = usize::min(limit as usize, 15).max(1);
    let pool_limit_i64 = i64::from(limit.clamp(120, 240));

    // 1. Single tracks (title / artist / album / file_name) + extra grouping keys for O(1) bucketing
    let (tracks, album_tracks, album_artist_tracks, genre_tracks, folder_tracks) = {
        let mut stmt = conn.prepare(
            "SELECT t.id, t.title, t.artist_display, t.album_name, t.format,
                    t.sample_rate, t.bit_depth, t.bitrate_bps, t.duration_ms,
                    CASE WHEN f.content_fingerprint IS NOT NULL THEN 1 ELSE 0 END AS is_fav,
                    c.thumb_path, t.file_name,
                    t.album_artist, t.genre, t.parent_dir
             FROM tracks t
             LEFT JOIN favorites f ON f.content_fingerprint = t.content_fingerprint
             LEFT JOIN covers c ON c.cover_hash = t.cover_hash
             WHERE t.title LIKE ?1 ESCAPE '\\'
                OR t.artist_display LIKE ?1 ESCAPE '\\'
                OR t.album_name LIKE ?1 ESCAPE '\\'
                OR t.file_name LIKE ?1 ESCAPE '\\'
             ORDER BY t.title_sort_key ASC, t.id ASC
             LIMIT ?2",
        )?;
        let rows = stmt.query_map(params![pattern, pool_limit_i64], |r| {
            let summary = map_track_summary(r)?;
            let album_artist: String = r.get(12)?;
            let genre: String = r.get(13)?;
            let parent_dir: String = r.get(14)?;
            Ok((summary, album_artist, genre, parent_dir))
        })?;
        let mut all_tracks = Vec::new();
        let mut by_album: HashMap<String, Vec<TrackSummaryRow>> = HashMap::new();
        let mut by_album_artist: HashMap<String, Vec<TrackSummaryRow>> = HashMap::new();
        let mut by_genre: HashMap<String, Vec<TrackSummaryRow>> = HashMap::new();
        let mut by_folder: HashMap<String, Vec<TrackSummaryRow>> = HashMap::new();
        for item in rows {
            let (summary, album_artist, genre, parent_dir) = item?;
            let alb_entry = by_album.entry(summary.album_name.clone()).or_default();
            if alb_entry.len() < per_group_track_cap {
                alb_entry.push(summary.clone());
            }
            if !album_artist.is_empty() {
                let aa_entry = by_album_artist.entry(album_artist).or_default();
                if aa_entry.len() < per_group_track_cap {
                    aa_entry.push(summary.clone());
                }
            }
            let genre_entry = by_genre.entry(genre).or_default();
            if genre_entry.len() < per_group_track_cap {
                genre_entry.push(summary.clone());
            }
            let folder_entry = by_folder.entry(parent_dir).or_default();
            if folder_entry.len() < per_group_track_cap {
                folder_entry.push(summary.clone());
            }
            if all_tracks.len() < limit as usize {
                all_tracks.push(summary);
            }
        }
        (all_tracks, by_album, by_album_artist, by_genre, by_folder)
    };

    // 2. Playlists (match playlist name OR containing any matching track)
    let mut playlists = {
        let mut stmt = conn.prepare(
            "SELECT CAST(p.id AS TEXT), p.name,
                    CASE WHEN p.kind = 'external' AND p.parent_dir <> '' THEN p.parent_dir ELSE NULL END,
                    COUNT(DISTINCT pt.track_id),
                    NULL,
                    COALESCE(
                        (SELECT pt2.track_id
                         FROM playlist_tracks pt2
                         INNER JOIN tracks t2 ON t2.id = pt2.track_id
                         WHERE pt2.playlist_id = p.id
                           AND (t2.title LIKE ?1 ESCAPE '\\'
                                OR t2.artist_display LIKE ?1 ESCAPE '\\'
                                OR t2.album_name LIKE ?1 ESCAPE '\\'
                                OR t2.file_name LIKE ?1 ESCAPE '\\')
                         ORDER BY pt2.position ASC LIMIT 1),
                        (SELECT pt3.track_id FROM playlist_tracks pt3
                         WHERE pt3.playlist_id = p.id
                         ORDER BY pt3.position ASC LIMIT 1)
                    )
             FROM playlists p
             LEFT JOIN playlist_tracks pt ON pt.playlist_id = p.id
             LEFT JOIN tracks t ON t.id = pt.track_id
             WHERE p.name LIKE ?1 ESCAPE '\\'
                OR t.title LIKE ?1 ESCAPE '\\'
                OR t.artist_display LIKE ?1 ESCAPE '\\'
                OR t.album_name LIKE ?1 ESCAPE '\\'
                OR t.file_name LIKE ?1 ESCAPE '\\'
             GROUP BY p.id
             ORDER BY p.sort_key ASC, p.id ASC
             LIMIT ?2",
        )?;
        let rows = stmt.query_map(params![pattern, limit_i64], |r| {
            Ok(SearchGroupMatchRow {
                id: r.get(0)?,
                title: r.get(1)?,
                subtitle: r.get(2)?,
                track_count: r.get::<_, i64>(3)?.max(0) as u32,
                thumb_cover_path: r.get(4)?,
                first_track_id: r.get(5)?,
                matched_tracks: Vec::new(),
            })
        })?;
        collect_rows(rows)?
    };
    if !playlists.is_empty() {
        let sql_match = format!(
            "{TRACK_SUMMARY_SELECT}
             INNER JOIN playlist_tracks pt ON pt.track_id = t.id
             WHERE pt.playlist_id = ?1
               AND (t.title LIKE ?2 ESCAPE '\\'
                    OR t.artist_display LIKE ?2 ESCAPE '\\'
                    OR t.album_name LIKE ?2 ESCAPE '\\'
                    OR t.file_name LIKE ?2 ESCAPE '\\')
             ORDER BY pt.position ASC
             LIMIT ?3"
        );
        let sql_fallback = format!(
            "{TRACK_SUMMARY_SELECT}
             INNER JOIN playlist_tracks pt ON pt.track_id = t.id
             WHERE pt.playlist_id = ?1
             ORDER BY pt.position ASC
             LIMIT ?2"
        );
        let mut stmt_match = conn.prepare(&sql_match)?;
        let mut stmt_fallback = conn.prepare(&sql_fallback)?;
        let cap_i64 = per_group_track_cap as i64;
        for pl in &mut playlists {
            if let Ok(pl_id) = pl.id.parse::<i64>() {
                let matched = collect_rows(
                    stmt_match.query_map(params![pl_id, pattern, cap_i64], map_track_summary)?,
                )?;
                pl.matched_tracks = if !matched.is_empty() {
                    matched
                } else {
                    collect_rows(
                        stmt_fallback.query_map(params![pl_id, cap_i64], map_track_summary)?,
                    )?
                };
            }
        }
    }

    // 3. Albums (match album name OR containing any matching track)
    let mut albums = {
        let mut stmt = conn.prepare(
            "SELECT t.album_name, t.album_name, MIN(t.album_artist), COUNT(*),
                    MIN(c.thumb_path),
                    COALESCE(
                        MIN(CASE WHEN t.title LIKE ?1 ESCAPE '\\'
                                   OR t.artist_display LIKE ?1 ESCAPE '\\'
                                   OR t.file_name LIKE ?1 ESCAPE '\\'
                                 THEN t.id ELSE NULL END),
                        MIN(t.id)
                    )
             FROM tracks t
             LEFT JOIN covers c ON c.cover_hash = t.cover_hash
             WHERE t.album_name LIKE ?1 ESCAPE '\\'
                OR t.title LIKE ?1 ESCAPE '\\'
                OR t.artist_display LIKE ?1 ESCAPE '\\'
                OR t.file_name LIKE ?1 ESCAPE '\\'
             GROUP BY t.album_name
             ORDER BY MIN(t.album_sort_key) ASC
             LIMIT ?2",
        )?;
        let rows = stmt.query_map(params![pattern, limit_i64], |r| {
            Ok(SearchGroupMatchRow {
                id: r.get(0)?,
                title: r.get(1)?,
                subtitle: r.get(2)?,
                track_count: r.get::<_, i64>(3)?.max(0) as u32,
                thumb_cover_path: r.get(4)?,
                first_track_id: r.get(5)?,
                matched_tracks: Vec::new(),
            })
        })?;
        collect_rows(rows)?
    };
    for alb in &mut albums {
        if let Some(items) = album_tracks.get(&alb.id) {
            alb.matched_tracks = items.clone();
        } else {
            alb.matched_tracks = query_tracks(
                conn,
                &TrackFilter::ByAlbum(alb.id.clone()),
                0,
                per_group_track_cap as u32,
            )?
            .items;
        }
    }

    // 4. Artists (match artist name OR containing any matching track)
    let mut artists = {
        let mut stmt = conn.prepare(
            "SELECT CAST(a.id AS TEXT), a.name, NULL, COUNT(DISTINCT ta.track_id),
                    c.thumb_path,
                    COALESCE(
                        MIN(CASE WHEN t.title LIKE ?1 ESCAPE '\\'
                                   OR t.album_name LIKE ?1 ESCAPE '\\'
                                   OR t.file_name LIKE ?1 ESCAPE '\\'
                                 THEN t.id ELSE NULL END),
                        MIN(ta.track_id)
                    )
             FROM artists a
             INNER JOIN track_artists ta ON ta.artist_id = a.id AND ta.role = 'artist'
             INNER JOIN tracks t ON t.id = ta.track_id
             LEFT JOIN covers c ON c.cover_hash = a.cover_hash
             WHERE a.name LIKE ?1 ESCAPE '\\'
                OR t.title LIKE ?1 ESCAPE '\\'
                OR t.artist_display LIKE ?1 ESCAPE '\\'
                OR t.album_name LIKE ?1 ESCAPE '\\'
                OR t.file_name LIKE ?1 ESCAPE '\\'
             GROUP BY a.id
             ORDER BY a.sort_key ASC, a.id ASC
             LIMIT ?2",
        )?;
        let rows = stmt.query_map(params![pattern, limit_i64], |r| {
            Ok(SearchGroupMatchRow {
                id: r.get(0)?,
                title: r.get(1)?,
                subtitle: r.get(2)?,
                track_count: r.get::<_, i64>(3)?.max(0) as u32,
                thumb_cover_path: r.get(4)?,
                first_track_id: r.get(5)?,
                matched_tracks: Vec::new(),
            })
        })?;
        collect_rows(rows)?
    };
    if !artists.is_empty() {
        let sql_match = format!(
            "{TRACK_SUMMARY_SELECT}
             INNER JOIN track_artists ta ON ta.track_id = t.id AND ta.role = 'artist'
             WHERE ta.artist_id = ?1
               AND (t.title LIKE ?2 ESCAPE '\\'
                    OR t.artist_display LIKE ?2 ESCAPE '\\'
                    OR t.album_name LIKE ?2 ESCAPE '\\'
                    OR t.file_name LIKE ?2 ESCAPE '\\')
             ORDER BY t.title_sort_key ASC, t.id ASC
             LIMIT ?3"
        );
        let sql_fallback = format!(
            "{TRACK_SUMMARY_SELECT}
             INNER JOIN track_artists ta ON ta.track_id = t.id AND ta.role = 'artist'
             WHERE ta.artist_id = ?1
             ORDER BY t.title_sort_key ASC, t.id ASC
             LIMIT ?2"
        );
        let mut stmt_match = conn.prepare(&sql_match)?;
        let mut stmt_fallback = conn.prepare(&sql_fallback)?;
        let cap_i64 = per_group_track_cap as i64;
        for artist in &mut artists {
            if let Ok(artist_id) = artist.id.parse::<i64>() {
                let matched = collect_rows(
                    stmt_match
                        .query_map(params![artist_id, pattern, cap_i64], map_track_summary)?,
                )?;
                artist.matched_tracks = if !matched.is_empty() {
                    matched
                } else {
                    collect_rows(
                        stmt_fallback.query_map(params![artist_id, cap_i64], map_track_summary)?,
                    )?
                };
            }
        }
    }

    // 4b. Album Artists (match album_artist OR containing any matching track)
    let mut album_artists = {
        let mut stmt = conn.prepare(
            "SELECT t.album_artist, t.album_artist, NULL, COUNT(*),
                    MIN(c.thumb_path),
                    COALESCE(
                        MIN(CASE WHEN t.title LIKE ?1 ESCAPE '\\'
                                   OR t.artist_display LIKE ?1 ESCAPE '\\'
                                   OR t.album_name LIKE ?1 ESCAPE '\\'
                                   OR t.file_name LIKE ?1 ESCAPE '\\'
                                 THEN t.id ELSE NULL END),
                        MIN(t.id)
                    )
             FROM tracks t
             LEFT JOIN covers c ON c.cover_hash = t.cover_hash
             WHERE t.album_artist <> ''
               AND (t.album_artist LIKE ?1 ESCAPE '\\'
                    OR t.title LIKE ?1 ESCAPE '\\'
                    OR t.artist_display LIKE ?1 ESCAPE '\\'
                    OR t.album_name LIKE ?1 ESCAPE '\\'
                    OR t.file_name LIKE ?1 ESCAPE '\\')
             GROUP BY t.album_artist
             ORDER BY MIN(t.album_artist_sort_key) ASC
             LIMIT ?2",
        )?;
        let rows = stmt.query_map(params![pattern, limit_i64], |r| {
            Ok(SearchGroupMatchRow {
                id: r.get(0)?,
                title: r.get(1)?,
                subtitle: r.get(2)?,
                track_count: r.get::<_, i64>(3)?.max(0) as u32,
                thumb_cover_path: r.get(4)?,
                first_track_id: r.get(5)?,
                matched_tracks: Vec::new(),
            })
        })?;
        collect_rows(rows)?
    };
    for aa in &mut album_artists {
        if let Some(items) = album_artist_tracks.get(&aa.id) {
            aa.matched_tracks = items.clone();
        } else {
            aa.matched_tracks = query_tracks(
                conn,
                &TrackFilter::ByAlbumArtist(aa.id.clone()),
                0,
                per_group_track_cap as u32,
            )?
            .items;
        }
    }

    // 5. Genres (match genre OR containing any matching track)
    let mut genres = {
        let mut stmt = conn.prepare(
            "SELECT t.genre, t.genre, NULL, COUNT(*),
                    MIN(c.thumb_path),
                    COALESCE(
                        MIN(CASE WHEN t.title LIKE ?1 ESCAPE '\\'
                                   OR t.artist_display LIKE ?1 ESCAPE '\\'
                                   OR t.album_name LIKE ?1 ESCAPE '\\'
                                   OR t.file_name LIKE ?1 ESCAPE '\\'
                                 THEN t.id ELSE NULL END),
                        MIN(t.id)
                    )
             FROM tracks t
             LEFT JOIN covers c ON c.cover_hash = t.cover_hash
             WHERE t.genre LIKE ?1 ESCAPE '\\'
                OR t.title LIKE ?1 ESCAPE '\\'
                OR t.artist_display LIKE ?1 ESCAPE '\\'
                OR t.album_name LIKE ?1 ESCAPE '\\'
                OR t.file_name LIKE ?1 ESCAPE '\\'
             GROUP BY t.genre
             ORDER BY MIN(t.genre_sort_key) ASC
             LIMIT ?2",
        )?;
        let rows = stmt.query_map(params![pattern, limit_i64], |r| {
            Ok(SearchGroupMatchRow {
                id: r.get(0)?,
                title: r.get(1)?,
                subtitle: r.get(2)?,
                track_count: r.get::<_, i64>(3)?.max(0) as u32,
                thumb_cover_path: r.get(4)?,
                first_track_id: r.get(5)?,
                matched_tracks: Vec::new(),
            })
        })?;
        collect_rows(rows)?
    };
    for genre in &mut genres {
        if let Some(items) = genre_tracks.get(&genre.id) {
            genre.matched_tracks = items.clone();
        } else {
            genre.matched_tracks = query_tracks(
                conn,
                &TrackFilter::ByGenre(genre.id.clone()),
                0,
                per_group_track_cap as u32,
            )?
            .items;
        }
    }

    // 6. Folders (match folder path OR containing any matching track)
    let mut folders = {
        let mut stmt = conn.prepare(
            "SELECT t.parent_dir, COUNT(*), MIN(c.thumb_path),
                    COALESCE(
                        MIN(CASE WHEN t.title LIKE ?1 ESCAPE '\\'
                                   OR t.artist_display LIKE ?1 ESCAPE '\\'
                                   OR t.album_name LIKE ?1 ESCAPE '\\'
                                   OR t.file_name LIKE ?1 ESCAPE '\\'
                                 THEN t.id ELSE NULL END),
                        MIN(t.id)
                    )
             FROM tracks t
             LEFT JOIN covers c ON c.cover_hash = t.cover_hash
             WHERE t.parent_dir LIKE ?1 ESCAPE '\\'
                OR t.title LIKE ?1 ESCAPE '\\'
                OR t.artist_display LIKE ?1 ESCAPE '\\'
                OR t.album_name LIKE ?1 ESCAPE '\\'
                OR t.file_name LIKE ?1 ESCAPE '\\'
             GROUP BY t.parent_dir
             ORDER BY t.parent_dir ASC
             LIMIT ?2",
        )?;
        let rows = stmt.query_map(params![pattern, limit_i64], |r| {
            let parent_dir: String = r.get(0)?;
            let leaf = parent_dir
                .trim_end_matches('/')
                .rsplit('/')
                .next()
                .filter(|s| !s.is_empty())
                .unwrap_or(&parent_dir)
                .to_string();
            Ok(SearchGroupMatchRow {
                id: parent_dir.clone(),
                title: leaf,
                subtitle: Some(parent_dir),
                track_count: r.get::<_, i64>(1)?.max(0) as u32,
                thumb_cover_path: r.get(2)?,
                first_track_id: r.get(3)?,
                matched_tracks: Vec::new(),
            })
        })?;
        collect_rows(rows)?
    };
    for folder in &mut folders {
        if let Some(items) = folder_tracks.get(&folder.id) {
            folder.matched_tracks = items.clone();
        } else {
            folder.matched_tracks = query_tracks(
                conn,
                &TrackFilter::ByFolder(folder.id.clone()),
                0,
                per_group_track_cap as u32,
            )?
            .items;
        }
    }

    Ok(GroupedSearchResult {
        query: trimmed.to_string(),
        tracks,
        playlists,
        albums,
        artists,
        album_artists,
        genres,
        folders,
    })
}

pub fn search_tracks(
    conn: &Connection,
    query: &str,
    offset: u32,
    limit: u32,
) -> Result<TrackPage, LibraryError> {
    let trimmed = query.trim();
    if trimmed.is_empty() {
        return Ok(TrackPage {
            items: Vec::new(),
            total_count: 0,
            offset,
            has_more: false,
        });
    }

    let limit = clamp_limit(limit);
    let escaped = trimmed
        .replace('\\', "\\\\")
        .replace('%', "\\%")
        .replace('_', "\\_");
    let pattern = format!("%{escaped}%");

    let total: i64 = conn.query_row(
        "SELECT COUNT(*) FROM tracks
         WHERE title LIKE ?1 ESCAPE '\\'
            OR artist_display LIKE ?1 ESCAPE '\\'
            OR album_name LIKE ?1 ESCAPE '\\'",
        params![pattern],
        |r| r.get(0),
    )?;

    let sql = format!(
        "{TRACK_SUMMARY_SELECT}
         WHERE t.title LIKE ?1 ESCAPE '\\'
            OR t.artist_display LIKE ?1 ESCAPE '\\'
            OR t.album_name LIKE ?1 ESCAPE '\\'
         ORDER BY t.title_sort_key ASC, t.id ASC
         LIMIT ?2 OFFSET ?3"
    );
    let mut stmt = conn.prepare(&sql)?;
    let rows = stmt.query_map(
        params![pattern, i64::from(limit), i64::from(offset)],
        map_track_summary,
    )?;
    let items = collect_rows(rows)?;
    let total_count = total as u32;
    let has_more = offset.saturating_add(items.len() as u32) < total_count;

    Ok(TrackPage {
        items,
        total_count,
        offset,
        has_more,
    })
}

pub fn get_track_detail(
    conn: &Connection,
    track_id: i64,
) -> Result<Option<TrackDetailRow>, LibraryError> {
    let base = conn
        .query_row(
            "SELECT t.id, t.path, t.file_name, t.file_size, t.content_fingerprint,
                    t.title, t.artist_display, t.album_name, t.album_artist, t.genre,
                    t.format, t.codec, t.channels, t.sample_rate, t.bit_depth,
                    t.bitrate_bps, t.duration_ms, t.track_number, t.disc_number, t.year,
                    CASE WHEN f.content_fingerprint IS NOT NULL THEN 1 ELSE 0 END AS is_fav,
                    t.play_count, t.cover_hash, c.thumb_path, c.medium_path
             FROM tracks t
             LEFT JOIN favorites f ON f.content_fingerprint = t.content_fingerprint
             LEFT JOIN covers c ON c.cover_hash = t.cover_hash
             WHERE t.id = ?1",
            params![track_id],
            |row| {
                let format_str: String = row.get(10)?;
                let format = AudioFormat::from_extension(&format_str);
                let sample_rate_hz = row.get::<_, i64>(13)?.max(0) as u32;
                let bit_depth = row.get::<_, i64>(14)?.max(0) as u16;
                let file_name: String = row.get(2)?;
                let raw_title: String = row.get(5)?;
                Ok(TrackDetailRow {
                    id: row.get(0)?,
                    path: row.get(1)?,
                    title: resolve_display_title(&raw_title, &file_name),
                    file_name,
                    file_size: row.get::<_, i64>(3)?.max(0) as u64,
                    content_fingerprint: row.get(4)?,
                    artist_display: row.get(6)?,
                    artists: Vec::new(),
                    album_name: row.get(7)?,
                    album_artist: row.get(8)?,
                    genre: row.get(9)?,
                    format,
                    codec: row.get(11)?,
                    quality_badge: classify_quality(format, sample_rate_hz, bit_depth),
                    channels: row.get::<_, i64>(12)?.max(0) as u16,
                    sample_rate_hz,
                    bit_depth,
                    bitrate_bps: row.get::<_, i64>(15)?.max(0) as u32,
                    duration_ms: row.get::<_, i64>(16)?.max(0) as u64,
                    track_number: row.get::<_, Option<i64>>(17)?.map(|v| v.max(0) as u32),
                    disc_number: row.get::<_, Option<i64>>(18)?.map(|v| v.max(0) as u32),
                    year: row.get::<_, Option<i64>>(19)?.map(|v| v as i32),
                    is_favorite: row.get::<_, i64>(20)? != 0,
                    play_count: row.get::<_, i64>(21)?.max(0) as u64,
                    cover_hash: row.get(22)?,
                    thumb_cover_path: row.get(23)?,
                    medium_cover_path: row.get(24)?,
                })
            },
        )
        .optional()?;

    let Some(mut detail) = base else {
        return Ok(None);
    };

    let mut stmt = conn.prepare(
        "SELECT a.name FROM track_artists ta
         INNER JOIN artists a ON a.id = ta.artist_id
         WHERE ta.track_id = ?1 AND ta.role = 'artist'
         ORDER BY a.sort_key ASC",
    )?;
    let artist_rows = stmt.query_map(params![track_id], |r| r.get::<_, String>(0))?;
    detail.artists = collect_rows(artist_rows)?;
    Ok(Some(detail))
}

/// Toggles favorite status bound to the track's `content_fingerprint` (survives rename/move).
/// Returns `Ok(Some(new_is_favorite))` or `Ok(None)` if the track ID does not exist.
pub fn toggle_favorite(
    conn: &Connection,
    track_id: i64,
    now_ms: i64,
) -> Result<Option<bool>, LibraryError> {
    let track_info: Option<(String, String)> = conn
        .query_row(
            "SELECT content_fingerprint, path FROM tracks WHERE id = ?1",
            params![track_id],
            |row| Ok((row.get(0)?, row.get(1)?)),
        )
        .optional()?;

    let Some((fingerprint, path)) = track_info else {
        return Ok(None);
    };

    let deleted = conn.execute(
        "DELETE FROM favorites WHERE content_fingerprint = ?1",
        params![fingerprint],
    )?;
    if deleted > 0 {
        return Ok(Some(false));
    }

    conn.execute(
        "INSERT INTO favorites (content_fingerprint, last_track_id, fallback_path, created_at_ms)
         VALUES (?1, ?2, ?3, ?4)",
        params![fingerprint, track_id, path, now_ms],
    )?;
    Ok(Some(true))
}

/// Lists pruned subfolders, `.m3u` playlists, and direct tracks at `dir_path`.
/// When `dir_path` is `None`, returns top-level enabled library roots that contain tracks.
pub fn list_folder_entries(
    conn: &Connection,
    dir_path: Option<&str>,
) -> Result<FolderListing, LibraryError> {
    let Some(raw_dir) = dir_path.filter(|s| !s.trim().is_empty()) else {
        let roots = list_library_roots(conn)?;
        let mut folders = Vec::new();
        for root in roots.into_iter().filter(|r| r.enabled) {
            let prefix = format!("{}/%", root.path);
            let count: i64 = conn.query_row(
                "SELECT COUNT(*) FROM tracks WHERE parent_dir = ?1 OR parent_dir LIKE ?2",
                params![root.path, prefix],
                |r| r.get(0),
            )?;
            if count > 0 {
                folders.push(FolderEntryRow {
                    path: root.path,
                    name: root.display_name,
                    track_count: count as u32,
                });
            }
        }
        return Ok(FolderListing {
            current_path: None,
            folders,
            playlists: Vec::new(),
            tracks: Vec::new(),
        });
    };

    let current = normalize_dir_path(raw_dir);
    let prefix = format!("{current}/");
    let like_pattern = format!("{prefix}%");

    // Aggregate direct child subfolders (pruned: only directories containing >=1 track appear)
    let mut child_counts: BTreeMap<String, u32> = BTreeMap::new();
    {
        let mut stmt = conn.prepare(
            "SELECT parent_dir, COUNT(*) FROM tracks
             WHERE parent_dir LIKE ?1
             GROUP BY parent_dir",
        )?;
        let rows = stmt.query_map(params![like_pattern], |r| {
            Ok((r.get::<_, String>(0)?, r.get::<_, i64>(1)?.max(0) as u32))
        })?;
        for row in rows {
            let (dir, count) = row?;
            if let Some(rest) = dir.strip_prefix(&prefix) {
                if let Some(child_seg) = rest.split('/').next().filter(|s| !s.is_empty()) {
                    let child_full = format!("{current}/{child_seg}");
                    *child_counts.entry(child_full).or_insert(0) += count;
                }
            }
        }
    }

    // Also include subfolders that only contain playlists (doc/05 §1.3)
    let mut playlist_dirs: BTreeSet<String> = BTreeSet::new();
    {
        let mut stmt =
            conn.prepare("SELECT DISTINCT parent_dir FROM playlists WHERE parent_dir LIKE ?1")?;
        let rows = stmt.query_map(params![like_pattern], |r| r.get::<_, String>(0))?;
        for row in rows {
            let dir = row?;
            if let Some(rest) = dir.strip_prefix(&prefix) {
                if let Some(child_seg) = rest.split('/').next().filter(|s| !s.is_empty()) {
                    playlist_dirs.insert(format!("{current}/{child_seg}"));
                }
            }
        }
    }
    for pdir in playlist_dirs {
        child_counts.entry(pdir).or_insert(0);
    }

    let mut folders: Vec<FolderEntryRow> = child_counts
        .into_iter()
        .map(|(path, track_count)| {
            let name = path.rsplit('/').next().unwrap_or(&path).to_string();
            FolderEntryRow {
                path,
                name,
                track_count,
            }
        })
        .collect();
    folders.sort_by_key(|f| compute_sort_key(&f.name));

    // Direct .m3u playlists in this directory
    let playlists = {
        let mut stmt = conn.prepare(
            "SELECT p.id, p.name, COALESCE(p.source_path, ''), COUNT(pt.track_id)
             FROM playlists p
             LEFT JOIN playlist_tracks pt ON pt.playlist_id = p.id
             WHERE p.parent_dir = ?1
             GROUP BY p.id
             ORDER BY p.sort_key ASC",
        )?;
        let rows = stmt.query_map(params![current], |r| {
            Ok(FolderPlaylistRow {
                playlist_id: r.get(0)?,
                name: r.get(1)?,
                source_path: r.get(2)?,
                track_count: r.get::<_, i64>(3)?.max(0) as u32,
            })
        })?;
        collect_rows(rows)?
    };

    // Direct tracks in this directory (first 500 inline; full queue uses `query_track_ids(ByFolder)`)
    let tracks = query_tracks(conn, &TrackFilter::ByFolder(current.clone()), 0, 500)?.items;

    Ok(FolderListing {
        current_path: Some(current),
        folders,
        playlists,
        tracks,
    })
}

/// Returns the COMPLETE ordered list of track IDs matching `filter` with NO row cap,
/// matching `query_tracks` ordering 1:1 (so 1k / 10k / 1M playlists build full queues cleanly).
pub fn query_track_ids(conn: &Connection, filter: &TrackFilter) -> Result<Vec<i64>, LibraryError> {
    let mut ids = Vec::new();
    match filter {
        TrackFilter::All => {
            let mut stmt =
                conn.prepare("SELECT id FROM tracks ORDER BY title_sort_key ASC, id ASC")?;
            let rows = stmt.query_map([], |r| r.get::<_, i64>(0))?;
            for r in rows {
                ids.push(r?);
            }
        }
        TrackFilter::Favorites => {
            let mut stmt = conn.prepare(
                "SELECT t.id
                 FROM tracks t
                 INNER JOIN favorites f ON f.content_fingerprint = t.content_fingerprint
                 ORDER BY f.created_at_ms DESC, t.title_sort_key ASC",
            )?;
            let rows = stmt.query_map([], |r| r.get::<_, i64>(0))?;
            for r in rows {
                ids.push(r?);
            }
        }
        TrackFilter::HiRes => {
            let mut stmt = conn.prepare(
                "SELECT id FROM tracks WHERE is_hires = 1 ORDER BY title_sort_key ASC, id ASC",
            )?;
            let rows = stmt.query_map([], |r| r.get::<_, i64>(0))?;
            for r in rows {
                ids.push(r?);
            }
        }
        TrackFilter::Dsd => {
            let mut stmt = conn.prepare(
                "SELECT id FROM tracks WHERE is_dsd = 1 ORDER BY title_sort_key ASC, id ASC",
            )?;
            let rows = stmt.query_map([], |r| r.get::<_, i64>(0))?;
            for r in rows {
                ids.push(r?);
            }
        }
        TrackFilter::External => {
            let mut stmt = conn.prepare(
                "SELECT id FROM tracks WHERE source_type = 'external' ORDER BY title_sort_key ASC, id ASC",
            )?;
            let rows = stmt.query_map([], |r| r.get::<_, i64>(0))?;
            for r in rows {
                ids.push(r?);
            }
        }
        TrackFilter::ByArtist(artist_id) => {
            let mut stmt = conn.prepare(
                "SELECT t.id
                 FROM track_artists ta
                 INNER JOIN tracks t ON t.id = ta.track_id
                 WHERE ta.artist_id = ?1 AND ta.role = 'artist'
                 ORDER BY t.title_sort_key ASC, t.id ASC",
            )?;
            let rows = stmt.query_map(params![artist_id], |r| r.get::<_, i64>(0))?;
            for r in rows {
                ids.push(r?);
            }
        }
        TrackFilter::ByAlbum(album_name) => {
            let mut stmt = conn.prepare(
                "SELECT id
                 FROM tracks
                 WHERE album_name = ?1
                 ORDER BY COALESCE(disc_number, 0) ASC, COALESCE(track_number, 0) ASC, title_sort_key ASC, id ASC",
            )?;
            let rows = stmt.query_map(params![album_name], |r| r.get::<_, i64>(0))?;
            for r in rows {
                ids.push(r?);
            }
        }
        TrackFilter::ByAlbumArtist(album_artist) => {
            let mut stmt = conn.prepare(
                "SELECT id
                 FROM tracks
                 WHERE album_artist = ?1
                 ORDER BY album_sort_key ASC, COALESCE(disc_number, 0) ASC, COALESCE(track_number, 0) ASC, title_sort_key ASC",
            )?;
            let rows = stmt.query_map(params![album_artist], |r| r.get::<_, i64>(0))?;
            for r in rows {
                ids.push(r?);
            }
        }
        TrackFilter::ByGenre(genre) => {
            let mut stmt = conn.prepare(
                "SELECT id FROM tracks WHERE genre = ?1 ORDER BY title_sort_key ASC, id ASC",
            )?;
            let rows = stmt.query_map(params![genre], |r| r.get::<_, i64>(0))?;
            for r in rows {
                ids.push(r?);
            }
        }
        TrackFilter::ByPlaylist(playlist_id) => {
            let mut stmt = conn.prepare(
                "SELECT t.id
                 FROM playlist_tracks pt
                 INNER JOIN tracks t ON t.id = pt.track_id
                 WHERE pt.playlist_id = ?1
                 ORDER BY pt.position ASC",
            )?;
            let rows = stmt.query_map(params![playlist_id], |r| r.get::<_, i64>(0))?;
            for r in rows {
                ids.push(r?);
            }
        }
        TrackFilter::ByFolder(dir_path) => {
            let normalized = normalize_dir_path(dir_path);
            let mut stmt = conn.prepare(
                "SELECT id FROM tracks WHERE parent_dir = ?1 ORDER BY title_sort_key ASC, id ASC",
            )?;
            let rows = stmt.query_map(params![normalized], |r| r.get::<_, i64>(0))?;
            for r in rows {
                ids.push(r?);
            }
        }
    }
    Ok(ids)
}

/// Minimal neighbor preview row for Mini-Bar swipe carousel (`prev_track` / `next_track`).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct MiniTrackPreviewRow {
    pub track_id: i64,
    pub file_name: String,
    pub title: String,
    pub thumb_cover_path: Option<String>,
}

/// Fast primary-key lookup of a single track's filesystem path for on-demand playback & gapless preload.
pub fn get_track_path(conn: &Connection, track_id: i64) -> Result<Option<String>, LibraryError> {
    conn.query_row(
        "SELECT path FROM tracks WHERE id = ?1",
        params![track_id],
        |r| r.get::<_, String>(0),
    )
    .optional()
    .map_err(LibraryError::from)
}

/// Batch-fetches queue display metadata for a window of `track_ids` preserving exact input
/// order and duplicates (chunks queries at 400 IDs to stay well below SQLite's bind limit).
pub fn get_queue_items_by_ids(
    conn: &Connection,
    track_ids: &[i64],
) -> Result<Vec<Option<QueueItemRow>>, LibraryError> {
    if track_ids.is_empty() {
        return Ok(Vec::new());
    }

    let mut by_id: std::collections::HashMap<i64, QueueItemRow> =
        std::collections::HashMap::with_capacity(track_ids.len());

    for chunk in track_ids.chunks(400) {
        let placeholders = vec!["?"; chunk.len()].join(",");
        let sql = format!(
            "SELECT t.id, t.title, t.artist_display, t.format,
                    t.sample_rate, t.bit_depth, t.bitrate_bps, t.duration_ms,
                    c.thumb_path, t.file_name
             FROM tracks t
             LEFT JOIN covers c ON c.cover_hash = t.cover_hash
             WHERE t.id IN ({placeholders})"
        );
        let mut stmt = conn.prepare(&sql)?;
        let rows = stmt.query_map(rusqlite::params_from_iter(chunk.iter()), |row| {
            let id: i64 = row.get(0)?;
            let raw_title: String = row.get(1)?;
            let artist_display: String = row.get(2)?;
            let format_str: String = row.get(3)?;
            let format = AudioFormat::from_extension(&format_str);
            let sample_rate_hz = row.get::<_, i64>(4)?.max(0) as u32;
            let bit_depth = row.get::<_, i64>(5)?.max(0) as u16;
            let bitrate_bps = row.get::<_, i64>(6)?.max(0) as u32;
            let duration_ms = row.get::<_, i64>(7)?.max(0) as u64;
            let thumb_cover_path: Option<String> = row.get(8)?;
            let raw_file_name: String = row.get(9)?;
            Ok(QueueItemRow {
                track_id: id,
                title: resolve_display_title(&raw_title, &raw_file_name),
                artist_display,
                duration_ms,
                quality_badge: classify_quality(format, sample_rate_hz, bit_depth),
                sample_rate_hz,
                bit_depth,
                bitrate_bps,
                thumb_cover_path,
            })
        })?;
        for r in rows {
            let item = r?;
            by_id.insert(item.track_id, item);
        }
    }

    Ok(track_ids
        .iter()
        .map(|tid| by_id.get(tid).cloned())
        .collect())
}

/// Fetches minimal preview metadata (`file_name`, `title`, `thumb_cover_path`) for a single track.
pub fn get_mini_track_preview(
    conn: &Connection,
    track_id: i64,
) -> Result<Option<MiniTrackPreviewRow>, LibraryError> {
    conn.query_row(
        "SELECT t.id, t.file_name, t.title, c.thumb_path
         FROM tracks t
         LEFT JOIN covers c ON c.cover_hash = t.cover_hash
         WHERE t.id = ?1",
        params![track_id],
        |row| {
            let id: i64 = row.get(0)?;
            let file_name: String = row.get(1)?;
            let raw_title: String = row.get(2)?;
            let thumb_cover_path: Option<String> = row.get(3)?;
            Ok(MiniTrackPreviewRow {
                track_id: id,
                title: resolve_display_title(&raw_title, &file_name),
                file_name,
                thumb_cover_path,
            })
        },
    )
    .optional()
    .map_err(LibraryError::from)
}

/// Atomically persists the active playback queue (`play_queue` table), silently skipping any
/// synthetic or dangling IDs not present in `tracks` so foreign keys stay strictly valid.
pub fn save_play_queue(conn: &mut Connection, track_ids: &[i64]) -> Result<(), LibraryError> {
    let tx = conn.transaction()?;
    tx.execute("DELETE FROM play_queue", [])?;
    if !track_ids.is_empty() {
        let mut stmt = tx.prepare(
            "INSERT INTO play_queue (position, track_id)
             SELECT ?1, id FROM tracks WHERE id = ?2",
        )?;
        for (pos, &tid) in track_ids.iter().enumerate() {
            stmt.execute(params![pos as i64, tid])?;
        }
    }
    tx.commit()?;
    Ok(())
}

/// Restores the ordered track IDs saved in `play_queue` on app restart.
pub fn load_play_queue(conn: &Connection) -> Result<Vec<i64>, LibraryError> {
    let mut stmt = conn.prepare("SELECT track_id FROM play_queue ORDER BY position ASC")?;
    let rows = stmt.query_map([], |row| row.get::<_, i64>(0))?;
    let mut out = Vec::new();
    for row in rows {
        out.push(row?);
    }
    Ok(out)
}

// ============================================================================
// Internal / External Playlists (D16) & Track Deletion
// ============================================================================

/// Lists all playlists ordered with internal playlists first (`updated_at_ms DESC`),
/// followed by scanned external playlists (`sort_key ASC`).
pub fn list_playlists(conn: &Connection) -> Result<Vec<PlaylistSummaryRow>, LibraryError> {
    let mut stmt = conn.prepare(
        "SELECT p.id, p.name, p.kind, p.parent_dir, p.source_path, COUNT(pt.track_id), p.updated_at_ms
         FROM playlists p
         LEFT JOIN playlist_tracks pt ON pt.playlist_id = p.id
         GROUP BY p.id
         ORDER BY CASE WHEN p.kind = 'internal' THEN 0 ELSE 1 END ASC,
                  CASE WHEN p.kind = 'internal' THEN p.updated_at_ms ELSE 0 END DESC,
                  p.sort_key ASC, p.id ASC",
    )?;
    let rows = stmt.query_map([], |row| {
        let kind_str: String = row.get(2)?;
        let kind = PlaylistKind::parse(&kind_str);
        let parent_dir: String = row.get(3)?;
        let source_path: Option<String> = row.get(4)?;
        let source_label = if kind == PlaylistKind::External {
            let trimmed = parent_dir.trim_end_matches('/');
            trimmed
                .rsplit('/')
                .next()
                .filter(|s| !s.is_empty())
                .map(str::to_string)
        } else {
            None
        };
        Ok(PlaylistSummaryRow {
            id: row.get(0)?,
            name: row.get(1)?,
            kind,
            source_label,
            source_path,
            track_count: row.get::<_, i64>(5)?.max(0) as u32,
            updated_at_ms: row.get(6)?,
            cover_paths: Vec::new(),
        })
    })?;
    let mut playlists = collect_rows(rows)?;
    if !playlists.is_empty() {
        let mut cover_map: std::collections::HashMap<i64, Vec<String>> =
            std::collections::HashMap::new();
        let mut cover_stmt = conn.prepare(
            "SELECT pt.playlist_id, c.thumb_path
             FROM playlist_tracks pt
             INNER JOIN tracks t ON t.id = pt.track_id
             INNER JOIN covers c ON c.cover_hash = t.cover_hash
             WHERE c.thumb_path IS NOT NULL AND c.thumb_path != ''
             ORDER BY pt.playlist_id ASC, pt.position ASC",
        )?;
        let cover_rows = cover_stmt.query_map([], |row| {
            Ok((row.get::<_, i64>(0)?, row.get::<_, String>(1)?))
        })?;
        for pair in cover_rows {
            let (pid, thumb) = pair?;
            let entry = cover_map.entry(pid).or_default();
            if entry.len() < 4 && !entry.iter().any(|existing| existing == &thumb) {
                entry.push(thumb);
            }
        }
        for pl in &mut playlists {
            if let Some(paths) = cover_map.remove(&pl.id) {
                pl.cover_paths = paths;
            }
        }
    }
    Ok(playlists)
}

/// Creates a new user-managed internal playlist (`kind = 'internal'`).
pub fn create_internal_playlist(
    conn: &Connection,
    name: &str,
    now_ms: i64,
) -> Result<PlaylistSummaryRow, LibraryError> {
    let trimmed = name.trim();
    let sort_key = compute_sort_key(trimmed);
    conn.execute(
        "INSERT INTO playlists (name, sort_key, source_path, parent_dir, mtime_ms, kind, updated_at_ms, description)
         VALUES (?1, ?2, NULL, '', NULL, 'internal', ?3, '')",
        params![trimmed, sort_key, now_ms],
    )?;
    let id = conn.last_insert_rowid();
    Ok(PlaylistSummaryRow {
        id,
        name: trimmed.to_string(),
        kind: PlaylistKind::Internal,
        source_label: None,
        source_path: None,
        track_count: 0,
        updated_at_ms: now_ms,
        cover_paths: Vec::new(),
    })
}

/// Renames an internal playlist (`WHERE kind = 'internal'`). Returns `false` if missing or external.
pub fn rename_internal_playlist(
    conn: &Connection,
    playlist_id: i64,
    new_name: &str,
    now_ms: i64,
) -> Result<bool, LibraryError> {
    let trimmed = new_name.trim();
    let sort_key = compute_sort_key(trimmed);
    let changed = conn.execute(
        "UPDATE playlists
         SET name = ?1, sort_key = ?2, updated_at_ms = ?3
         WHERE id = ?4 AND kind = 'internal'",
        params![trimmed, sort_key, now_ms, playlist_id],
    )?;
    Ok(changed > 0)
}

/// Deletes an internal playlist (`WHERE kind = 'internal'`). Returns `false` if missing or external.
pub fn delete_internal_playlist(conn: &Connection, playlist_id: i64) -> Result<bool, LibraryError> {
    let changed = conn.execute(
        "DELETE FROM playlists WHERE id = ?1 AND kind = 'internal'",
        params![playlist_id],
    )?;
    Ok(changed > 0)
}

/// Appends a track to an internal playlist if not already present.
/// Returns `Ok(true)` if inserted, `Ok(false)` if already exists or playlist is not internal.
pub fn add_track_to_playlist(
    conn: &Connection,
    playlist_id: i64,
    track_id: i64,
    now_ms: i64,
) -> Result<bool, LibraryError> {
    let is_internal: Option<i64> = conn
        .query_row(
            "SELECT 1 FROM playlists WHERE id = ?1 AND kind = 'internal'",
            params![playlist_id],
            |r| r.get(0),
        )
        .optional()?;
    if is_internal.is_none() {
        return Ok(false);
    }

    let exists: Option<i64> = conn
        .query_row(
            "SELECT 1 FROM playlist_tracks WHERE playlist_id = ?1 AND track_id = ?2 LIMIT 1",
            params![playlist_id, track_id],
            |r| r.get(0),
        )
        .optional()?;
    if exists.is_some() {
        return Ok(false);
    }

    let next_pos: i64 = conn.query_row(
        "SELECT COALESCE(MAX(position), -1) + 1 FROM playlist_tracks WHERE playlist_id = ?1",
        params![playlist_id],
        |r| r.get(0),
    )?;
    conn.execute(
        "INSERT INTO playlist_tracks (playlist_id, position, track_id) VALUES (?1, ?2, ?3)",
        params![playlist_id, next_pos, track_id],
    )?;
    conn.execute(
        "UPDATE playlists SET updated_at_ms = ?1 WHERE id = ?2",
        params![now_ms, playlist_id],
    )?;
    Ok(true)
}

/// Removes a track from an internal playlist and compacts remaining row positions.
pub fn remove_track_from_playlist(
    conn: &Connection,
    playlist_id: i64,
    track_id: i64,
    now_ms: i64,
) -> Result<bool, LibraryError> {
    let is_internal: Option<i64> = conn
        .query_row(
            "SELECT 1 FROM playlists WHERE id = ?1 AND kind = 'internal'",
            params![playlist_id],
            |r| r.get(0),
        )
        .optional()?;
    if is_internal.is_none() {
        return Ok(false);
    }

    let deleted = conn.execute(
        "DELETE FROM playlist_tracks WHERE playlist_id = ?1 AND track_id = ?2",
        params![playlist_id, track_id],
    )?;
    if deleted == 0 {
        return Ok(false);
    }

    let remaining: Vec<i64> = {
        let mut stmt = conn.prepare(
            "SELECT track_id FROM playlist_tracks WHERE playlist_id = ?1 ORDER BY position ASC",
        )?;
        let rows = stmt.query_map(params![playlist_id], |r| r.get::<_, i64>(0))?;
        let mut out = Vec::new();
        for r in rows {
            out.push(r?);
        }
        out
    };
    conn.execute(
        "DELETE FROM playlist_tracks WHERE playlist_id = ?1",
        params![playlist_id],
    )?;
    let mut ins = conn.prepare(
        "INSERT INTO playlist_tracks (playlist_id, position, track_id) VALUES (?1, ?2, ?3)",
    )?;
    for (idx, tid) in remaining.into_iter().enumerate() {
        ins.execute(params![playlist_id, idx as i64, tid])?;
    }
    conn.execute(
        "UPDATE playlists SET updated_at_ms = ?1 WHERE id = ?2",
        params![now_ms, playlist_id],
    )?;
    Ok(true)
}

/// Deletes a track row by ID and removes any orphaned `favorites` fingerprint record.
/// Returns the deleted track's normalized file path, or `None` if not found.
pub fn delete_track_by_id(
    conn: &Connection,
    track_id: i64,
) -> Result<Option<String>, LibraryError> {
    let row: Option<(String, String)> = conn
        .query_row(
            "SELECT path, content_fingerprint FROM tracks WHERE id = ?1",
            params![track_id],
            |r| Ok((r.get(0)?, r.get(1)?)),
        )
        .optional()?;
    let Some((path, fingerprint)) = row else {
        return Ok(None);
    };
    conn.execute("DELETE FROM tracks WHERE id = ?1", params![track_id])?;
    let still_exists: i64 = conn.query_row(
        "SELECT COUNT(*) FROM tracks WHERE content_fingerprint = ?1",
        params![fingerprint],
        |r| r.get(0),
    )?;
    if still_exists == 0 {
        conn.execute(
            "DELETE FROM favorites WHERE content_fingerprint = ?1",
            params![fingerprint],
        )?;
    }
    Ok(Some(path))
}

/// Wipes all user data, media library tables, playlists, queue, favorites, covers & preferences
/// back to a fresh-install state while keeping Schema v2 intact.
pub fn reset_all_data(conn: &mut Connection) -> Result<(), LibraryError> {
    let tx = conn.transaction()?;
    tx.execute_batch(
        "DELETE FROM play_queue;
         DELETE FROM playlist_tracks;
         DELETE FROM playlists;
         DELETE FROM favorites;
         DELETE FROM track_artists;
         DELETE FROM artists;
         DELETE FROM tracks;
         DELETE FROM covers;
         DELETE FROM library_roots;
         DELETE FROM eq_profiles;
         DELETE FROM app_kv;
         INSERT INTO app_kv (key, value, updated_at) VALUES ('sort_key_version', '1', 0);
         INSERT INTO app_kv (key, value, updated_at) VALUES ('scan_generation', '0', 0);",
    )?;
    tx.commit()?;
    Ok(())
}

pub fn normalize_file_path(raw: &str) -> String {
    raw.trim().replace('\\', "/")
}

pub fn normalize_dir_path(raw: &str) -> String {
    let replaced = raw.trim().replace('\\', "/");
    if replaced == "/" {
        replaced
    } else {
        replaced.trim_end_matches('/').to_string()
    }
}

fn collect_rows<T>(
    rows: rusqlite::MappedRows<'_, impl FnMut(&rusqlite::Row<'_>) -> rusqlite::Result<T>>,
) -> Result<Vec<T>, LibraryError> {
    let mut out = Vec::new();
    for row in rows {
        out.push(row?);
    }
    Ok(out)
}
