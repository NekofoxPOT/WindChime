//! Two-stage bounded-parallel incremental media scanner (doc/05 §1.2, doc/08 G2).
//!
//! Guarantees:
//! 1. Cooperative cancellation via `Arc<AtomicBool>` (`cancel_scan`).
//! 2. Zero metadata decodes (`decoded_count == 0`) on an unchanged second incremental scan.
//! 3. Bounded `rayon` thread pool (`min(available_parallelism, 8)`) preventing I/O starvation.
//! 4. BLAKE3 cover deduplication + single-transaction atomic SQLite commit.

use std::collections::{HashMap, HashSet};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, AtomicU32, Ordering};
use std::sync::Arc;
use std::time::{Instant, UNIX_EPOCH};

use rayon::prelude::*;
use rusqlite::{params, Connection};
use walkdir::WalkDir;
use windchime_metadata::{extract_audio_metadata, is_supported_audio_path, ExtractedAudioFile};
use windchime_visual::{hash_cover_bytes, process_and_cache_cover, ProcessedCover};

use crate::dao::{
    get_kv, list_library_roots, normalize_dir_path, normalize_file_path, set_kv, upsert_cover,
    upsert_track, CoverRecord, UpsertTrackInput,
};
use crate::m3u::{import_m3u_file, is_m3u_path};
use crate::{LibraryError, LibraryRootKind};

/// Progress callback payload emitted during parallel extraction.
#[derive(Debug, Clone)]
pub struct ScanProgressSnapshot {
    pub scanned: u32,
    pub total: u32,
    pub current_file: String,
}

/// Summary metrics returned by [`scan_library`] (directly verifies G2 exit criteria ① & ②).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ScanReport {
    pub added: u32,
    pub updated: u32,
    pub removed: u32,
    pub skipped: u32,
    /// Number of files that actually underwent audio metadata decoding (must be 0 on unchanged rescan).
    pub decoded_count: u32,
    pub playlists_imported: u32,
    pub cancelled: bool,
    pub duration_ms: u64,
}

#[derive(Debug, Clone)]
struct DiscoveredAudio {
    abs_path: PathBuf,
    norm_path: String,
    root_dir: String,
    source_type: String,
    file_size: i64,
    mtime_ms: i64,
}

struct PreparedTrack {
    discovered: DiscoveredAudio,
    extracted: ExtractedAudioFile,
    cover_hash: Option<String>,
    processed_cover: Option<ProcessedCover>,
}

/// Executes a two-stage incremental (`full_rescan = false`) or full (`full_rescan = true`)
/// scan across all enabled `library_roots`.
pub fn scan_library<F>(
    conn: &mut Connection,
    cover_cache_dir: &Path,
    full_rescan: bool,
    cancel_flag: &Arc<AtomicBool>,
    mut on_progress: F,
) -> Result<ScanReport, LibraryError>
where
    F: FnMut(ScanProgressSnapshot) + Send,
{
    let started = Instant::now();
    let roots = list_library_roots(conn)?;
    let enabled_roots: Vec<_> = roots.into_iter().filter(|r| r.enabled).collect();

    if enabled_roots.is_empty() {
        let removed = conn.execute(
            "DELETE FROM tracks
             WHERE source_type != 'external'
               AND root_dir NOT IN (SELECT path FROM library_roots WHERE enabled = 1)",
            [],
        )? as u32;
        return Ok(ScanReport {
            added: 0,
            updated: 0,
            removed,
            skipped: 0,
            decoded_count: 0,
            playlists_imported: 0,
            cancelled: false,
            duration_ms: started.elapsed().as_millis() as u64,
        });
    }

    // Increment scan_generation in app_kv (doc/08 §6.1)
    let prev_gen: i64 = get_kv(conn, "scan_generation")?
        .and_then(|s| s.parse().ok())
        .unwrap_or(0);
    let current_gen = prev_gen + 1;

    // Stage 1: Walk enabled roots and collect audio + m3u metadata (lightweight stat only)
    let mut discovered_audio: Vec<DiscoveredAudio> = Vec::new();
    let mut discovered_m3u: Vec<PathBuf> = Vec::new();
    let mut scanned_roots: Vec<String> = Vec::new();

    for root in &enabled_roots {
        if cancel_flag.load(Ordering::Acquire) {
            return Ok(cancelled_report(started));
        }
        let norm_root = normalize_dir_path(&root.path);
        scanned_roots.push(norm_root.clone());
        let root_path = Path::new(&root.path);
        if !root_path.exists() {
            // Keep `norm_root` in `scanned_roots` so tracks from deleted folders get pruned cleanly.
            continue;
        }
        let source_type = match root.kind {
            LibraryRootKind::ImportedSandbox => "external",
            LibraryRootKind::UserFolder | LibraryRootKind::LegacyDownloadDir => "library",
        };

        for entry in WalkDir::new(root_path)
            .follow_links(false)
            .into_iter()
            .flatten()
        {
            if cancel_flag.load(Ordering::Acquire) {
                return Ok(cancelled_report(started));
            }
            if !entry.file_type().is_file() {
                continue;
            }
            let p = entry.path();
            if is_m3u_path(p) {
                discovered_m3u.push(p.to_path_buf());
                continue;
            }
            if !is_supported_audio_path(p) {
                continue;
            }
            let Ok(meta) = entry.metadata() else {
                continue;
            };
            let file_size = meta.len() as i64;
            let mtime_ms = meta
                .modified()
                .ok()
                .and_then(|t| t.duration_since(UNIX_EPOCH).ok())
                .map(|d| d.as_millis() as i64)
                .unwrap_or(0);

            discovered_audio.push(DiscoveredAudio {
                abs_path: p.to_path_buf(),
                norm_path: normalize_file_path(&p.to_string_lossy()),
                root_dir: norm_root.clone(),
                source_type: source_type.to_string(),
                file_size,
                mtime_ms,
            });
        }
    }

    // Load existing (path -> (file_size, mtime_ms)) and existing cover hashes for 0-decode fast path
    let existing_tracks = load_existing_track_stats(conn)?;
    let existing_covers = load_existing_cover_hashes(conn)?;

    let mut unchanged_paths: Vec<String> = Vec::new();
    let mut to_decode: Vec<(DiscoveredAudio, bool)> = Vec::new(); // (audio, is_update)

    for item in discovered_audio {
        if !full_rescan {
            if let Some(&(old_size, old_mtime)) = existing_tracks.get(&item.norm_path) {
                if old_size == item.file_size && old_mtime == item.mtime_ms {
                    unchanged_paths.push(item.norm_path);
                    continue;
                }
                to_decode.push((item, true));
                continue;
            }
        }
        let is_update = existing_tracks.contains_key(&item.norm_path);
        to_decode.push((item, is_update));
    }

    let total_to_decode = to_decode.len() as u32;
    let skipped = unchanged_paths.len() as u32;

    // Stage 2: Bounded parallel metadata + cover extraction (min(num_cpus, 8))
    let num_threads = std::thread::available_parallelism()
        .map(|n| n.get().clamp(1, 8))
        .unwrap_or(4);
    let pool = rayon::ThreadPoolBuilder::new()
        .num_threads(num_threads)
        .build()
        .map_err(|e| LibraryError::Io(std::io::Error::other(e.to_string())))?;

    let decoded_counter = AtomicU32::new(0);
    let existing_covers_ref = &existing_covers;

    let (tx_progress, rx_progress) = std::sync::mpsc::channel::<ScanProgressSnapshot>();

    let prepared_results: Vec<Option<(PreparedTrack, bool)>> = pool.install(|| {
        to_decode
            .into_par_iter()
            .map(|(item, is_update)| {
                if cancel_flag.load(Ordering::Acquire) {
                    return None;
                }
                let extracted = extract_audio_metadata(&item.abs_path).ok()?;
                let done = decoded_counter.fetch_add(1, Ordering::AcqRel) + 1;
                let _ = tx_progress.send(ScanProgressSnapshot {
                    scanned: done,
                    total: total_to_decode,
                    current_file: extracted.file_name.clone(),
                });

                let (cover_hash, processed_cover) = if let Some(raw) = &extracted.cover_bytes {
                    let hash = hash_cover_bytes(raw);
                    if existing_covers_ref.contains(&hash) {
                        (Some(hash), None)
                    } else if let Ok(processed) = process_and_cache_cover(raw, cover_cache_dir) {
                        (Some(processed.cover_hash.clone()), Some(processed))
                    } else {
                        (None, None)
                    }
                } else {
                    (None, None)
                };

                Some((
                    PreparedTrack {
                        discovered: item,
                        extracted,
                        cover_hash,
                        processed_cover,
                    },
                    is_update,
                ))
            })
            .collect()
    });
    drop(tx_progress);

    for snapshot in rx_progress {
        on_progress(snapshot);
    }

    if cancel_flag.load(Ordering::Acquire) {
        return Ok(cancelled_report(started));
    }

    // Stage 3: Single atomic SQLite transaction committing all changes
    let now_ms = std::time::SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_millis() as i64)
        .unwrap_or(0);

    let mut added: u32 = 0;
    let mut updated: u32 = 0;
    let mut inserted_covers: HashSet<String> = existing_covers;

    let tx = conn.transaction()?;

    // Mark unchanged tracks with current scan_generation (0 metadata decode I/O!)
    if !unchanged_paths.is_empty() {
        let mut mark_stmt = tx.prepare("UPDATE tracks SET last_seen_gen = ?1 WHERE path = ?2")?;
        for path in &unchanged_paths {
            mark_stmt.execute(params![current_gen, path])?;
        }
    }

    for entry in prepared_results.into_iter().flatten() {
        let (prepared, is_update) = entry;

        if let Some(processed) = prepared.processed_cover {
            if inserted_covers.insert(processed.cover_hash.clone()) {
                let record = CoverRecord {
                    cover_hash: processed.cover_hash,
                    thumb_path: normalize_file_path(&processed.thumb_path.to_string_lossy()),
                    medium_path: normalize_file_path(&processed.medium_path.to_string_lossy()),
                    avg_light: processed.palette.avg_luma,
                    is_light: processed.palette.is_light,
                    primary_color_argb: processed.palette.primary_color.to_argb_u32(0xFF),
                    dominant_colors_argb: [
                        processed.palette.dominant_colors[0].to_argb_u32(0xFF),
                        processed.palette.dominant_colors[1].to_argb_u32(0xFF),
                        processed.palette.dominant_colors[2].to_argb_u32(0xFF),
                    ],
                };
                upsert_cover(&tx, &record)?;
            }
        }

        let parent_dir = prepared
            .discovered
            .abs_path
            .parent()
            .map(|p| normalize_dir_path(&p.to_string_lossy()))
            .unwrap_or_default();

        let input = UpsertTrackInput {
            path: prepared.discovered.norm_path,
            source_type: prepared.discovered.source_type,
            root_dir: prepared.discovered.root_dir,
            parent_dir,
            file_name: prepared.extracted.file_name,
            file_size: prepared.discovered.file_size,
            mtime_ms: prepared.discovered.mtime_ms,
            inode: None,
            content_fingerprint: prepared.extracted.fingerprint.to_hex(),
            format: prepared.extracted.format,
            codec: prepared.extracted.codec,
            channels: prepared.extracted.channels,
            sample_rate_hz: prepared.extracted.sample_rate_hz,
            bit_depth: prepared.extracted.bit_depth,
            bitrate_bps: prepared.extracted.bitrate_bps,
            duration_ms: prepared.extracted.duration_ms,
            title: prepared.extracted.title,
            artist_display: prepared.extracted.artist_display,
            explicit_artists: prepared.extracted.artists,
            album_name: prepared.extracted.album_name,
            album_artist: prepared.extracted.album_artist,
            genre: prepared.extracted.genre,
            track_number: prepared.extracted.track_number,
            disc_number: prepared.extracted.disc_number,
            year: prepared.extracted.year,
            cover_hash: prepared.cover_hash,
            has_embedded_lyrics: prepared.extracted.has_embedded_lyrics,
            last_seen_gen: current_gen,
            added_at_ms: now_ms,
        };
        upsert_track(&tx, &input)?;
        if is_update {
            updated += 1;
        } else {
            added += 1;
        }
    }

    // Remove tracks under scanned roots that were not seen in `current_gen`, plus any
    // orphaned tracks belonging to disabled or removed non-external roots.
    // (favorites stay intact in `favorites` table via `content_fingerprint`!)
    let mut removed: u32 = 0;
    for root in &scanned_roots {
        let deleted = tx.execute(
            "DELETE FROM tracks WHERE root_dir = ?1 AND last_seen_gen < ?2",
            params![root, current_gen],
        )?;
        removed += deleted as u32;
    }
    let orphaned = tx.execute(
        "DELETE FROM tracks
         WHERE source_type != 'external'
           AND root_dir NOT IN (SELECT path FROM library_roots WHERE enabled = 1)",
        [],
    )?;
    removed += orphaned as u32;

    // Import discovered .m3u / .m3u8 playlists
    let mut playlists_imported: u32 = 0;
    for m3u_path in &discovered_m3u {
        if import_m3u_file(&tx, m3u_path).is_ok() {
            playlists_imported += 1;
        }
    }

    set_kv(&tx, "scan_generation", &current_gen.to_string(), now_ms)?;
    tx.commit()?;

    Ok(ScanReport {
        added,
        updated,
        removed,
        skipped,
        decoded_count: decoded_counter.load(Ordering::Acquire),
        playlists_imported,
        cancelled: false,
        duration_ms: started.elapsed().as_millis() as u64,
    })
}

fn load_existing_track_stats(
    conn: &Connection,
) -> Result<HashMap<String, (i64, i64)>, LibraryError> {
    let mut stmt = conn.prepare("SELECT path, file_size, mtime_ms FROM tracks")?;
    let rows = stmt.query_map([], |r| {
        Ok((
            r.get::<_, String>(0)?,
            (r.get::<_, i64>(1)?, r.get::<_, i64>(2)?),
        ))
    })?;
    let mut map = HashMap::new();
    for row in rows {
        let (path, stats) = row?;
        map.insert(path, stats);
    }
    Ok(map)
}

fn load_existing_cover_hashes(conn: &Connection) -> Result<HashSet<String>, LibraryError> {
    let mut stmt = conn.prepare("SELECT cover_hash FROM covers")?;
    let rows = stmt.query_map([], |r| r.get::<_, String>(0))?;
    let mut set = HashSet::new();
    for row in rows {
        set.insert(row?);
    }
    Ok(set)
}

fn cancelled_report(started: Instant) -> ScanReport {
    ScanReport {
        added: 0,
        updated: 0,
        removed: 0,
        skipped: 0,
        decoded_count: 0,
        playlists_imported: 0,
        cancelled: true,
        duration_ms: started.elapsed().as_millis() as u64,
    }
}

/// Imports externally picked files **by reference** (no copy) and indexes them as
/// `source_type = 'external'` tracks. Used by HarmonyOS `AudioViewPicker` imports.
pub fn import_external_files(
    conn: &mut Connection,
    cover_cache_dir: &Path,
    paths: &[String],
) -> Result<u32, LibraryError> {
    let now_ms = std::time::SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_millis() as i64)
        .unwrap_or(0);
    let mut inserted_covers = load_existing_cover_hashes(conn)?;
    let tx = conn.transaction()?;
    let mut added: u32 = 0;

    for raw in paths {
        let abs = PathBuf::from(raw);
        let meta = match std::fs::metadata(&abs) {
            Ok(m) => m,
            Err(_) => continue,
        };
        let file_size = meta.len() as i64;
        let mtime_ms = meta
            .modified()
            .ok()
            .and_then(|t| t.duration_since(UNIX_EPOCH).ok())
            .map(|d| d.as_millis() as i64)
            .unwrap_or(0);
        let extracted = match extract_audio_metadata(&abs) {
            Ok(e) => e,
            Err(_) => continue,
        };

        let (cover_hash, processed_cover) = if let Some(raw_cover) = &extracted.cover_bytes {
            let hash = hash_cover_bytes(raw_cover);
            if inserted_covers.contains(&hash) {
                (Some(hash), None)
            } else if let Ok(processed) = process_and_cache_cover(raw_cover, cover_cache_dir) {
                (Some(processed.cover_hash.clone()), Some(processed))
            } else {
                (None, None)
            }
        } else {
            (None, None)
        };

        if let Some(processed) = processed_cover {
            if inserted_covers.insert(processed.cover_hash.clone()) {
                let record = CoverRecord {
                    cover_hash: processed.cover_hash,
                    thumb_path: normalize_file_path(&processed.thumb_path.to_string_lossy()),
                    medium_path: normalize_file_path(&processed.medium_path.to_string_lossy()),
                    avg_light: processed.palette.avg_luma,
                    is_light: processed.palette.is_light,
                    primary_color_argb: processed.palette.primary_color.to_argb_u32(0xFF),
                    dominant_colors_argb: [
                        processed.palette.dominant_colors[0].to_argb_u32(0xFF),
                        processed.palette.dominant_colors[1].to_argb_u32(0xFF),
                        processed.palette.dominant_colors[2].to_argb_u32(0xFF),
                    ],
                };
                upsert_cover(&tx, &record)?;
            }
        }

        let parent_dir = abs
            .parent()
            .map(|p| normalize_dir_path(&p.to_string_lossy()))
            .unwrap_or_default();
        let input = UpsertTrackInput {
            path: normalize_file_path(raw),
            source_type: "external".to_string(),
            root_dir: parent_dir.clone(),
            parent_dir,
            file_name: extracted.file_name,
            file_size,
            mtime_ms,
            inode: None,
            content_fingerprint: extracted.fingerprint.to_hex(),
            format: extracted.format,
            codec: extracted.codec,
            channels: extracted.channels,
            sample_rate_hz: extracted.sample_rate_hz,
            bit_depth: extracted.bit_depth,
            bitrate_bps: extracted.bitrate_bps,
            duration_ms: extracted.duration_ms,
            title: extracted.title,
            artist_display: extracted.artist_display,
            explicit_artists: extracted.artists,
            album_name: extracted.album_name,
            album_artist: extracted.album_artist,
            genre: extracted.genre,
            track_number: extracted.track_number,
            disc_number: extracted.disc_number,
            year: extracted.year,
            cover_hash,
            has_embedded_lyrics: extracted.has_embedded_lyrics,
            last_seen_gen: 0,
            added_at_ms: now_ms,
        };
        upsert_track(&tx, &input)?;
        added += 1;
    }

    tx.commit()?;
    Ok(added)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::dao::{query_tracks, upsert_library_root, TrackFilter};
    use crate::schema::init_database;

    fn write_wav(path: &Path, sr: u32, bits: u16) {
        let channels: u16 = 2;
        let byte_rate = sr * u32::from(channels) * u32::from(bits / 8);
        let block_align = channels * (bits / 8);
        let data_size = byte_rate / 10; // 100ms
        let mut buf = Vec::with_capacity(44 + data_size as usize);
        buf.extend_from_slice(b"RIFF");
        buf.extend_from_slice(&(36 + data_size).to_le_bytes());
        buf.extend_from_slice(b"WAVEfmt ");
        buf.extend_from_slice(&16u32.to_le_bytes());
        buf.extend_from_slice(&1u16.to_le_bytes());
        buf.extend_from_slice(&channels.to_le_bytes());
        buf.extend_from_slice(&sr.to_le_bytes());
        buf.extend_from_slice(&byte_rate.to_le_bytes());
        buf.extend_from_slice(&block_align.to_le_bytes());
        buf.extend_from_slice(&bits.to_le_bytes());
        buf.extend_from_slice(b"data");
        buf.extend_from_slice(&data_size.to_le_bytes());
        buf.resize(44 + data_size as usize, 0);
        std::fs::write(path, buf).unwrap();
    }

    #[test]
    fn external_imports_never_count_under_library_folders() {
        let root_dir =
            std::env::temp_dir().join(format!("windchime_ext_test_{}", std::process::id()));
        let cache_dir = root_dir.join("_cache");
        let music_dir = root_dir.join("music");
        let _ = std::fs::remove_dir_all(&root_dir);
        std::fs::create_dir_all(&music_dir).unwrap();
        std::fs::create_dir_all(&cache_dir).unwrap();

        let mut conn = Connection::open_in_memory().unwrap();
        init_database(&mut conn).unwrap();
        upsert_library_root(
            &conn,
            &music_dir.to_string_lossy(),
            "Download",
            LibraryRootKind::LegacyDownloadDir,
            1_000,
        )
        .unwrap();

        // A library file found by the scanner...
        let library_file = music_dir.join("library.wav");
        write_wav(&library_file, 44_100, 16);
        let cancel = Arc::new(AtomicBool::new(false));
        scan_library(&mut conn, &cache_dir, false, &cancel, |_| {}).unwrap();

        // ...and an external pick that physically lives in the same folder.
        let external_file = music_dir.join("picked.wav");
        write_wav(&external_file, 44_100, 16);
        import_external_files(&mut conn, &cache_dir, &[external_file.to_string_lossy().into()])
            .unwrap();

        let listing = crate::dao::list_folder_entries(&conn, None).unwrap();
        let root = listing
            .folders
            .first()
            .expect("library root must still be listed");
        assert_eq!(
            root.track_count, 1,
            "external picks must not be counted under the library root"
        );

        let root_path = root.path.clone();
        let folder = crate::dao::list_folder_entries(&conn, Some(&root_path)).unwrap();
        assert_eq!(folder.tracks.len(), 1, "folder view stays library-only");

        let _ = std::fs::remove_dir_all(&root_dir);
    }

    #[test]
    fn incremental_scan_decodes_zero_files_on_second_run_and_supports_cancellation() {
        let root_dir =
            std::env::temp_dir().join(format!("windchime_scan_test_{}", std::process::id()));
        let cache_dir = root_dir.join("_cache");
        let music_dir = root_dir.join("music");
        let _ = std::fs::remove_dir_all(&root_dir);
        std::fs::create_dir_all(&music_dir).unwrap();

        write_wav(&music_dir.join("01_alpha.wav"), 44_100, 16);
        write_wav(&music_dir.join("02_hires.wav"), 96_000, 24);
        std::fs::write(
            music_dir.join("favorites.m3u8"),
            "#EXTM3U\n01_alpha.wav\n02_hires.wav\n",
        )
        .unwrap();

        let mut conn = Connection::open_in_memory().unwrap();
        init_database(&mut conn).unwrap();
        upsert_library_root(
            &conn,
            &music_dir.to_string_lossy(),
            "TestMusic",
            LibraryRootKind::UserFolder,
            1_000,
        )
        .unwrap();

        // First scan: decodes 2 files and imports 1 playlist
        let cancel = Arc::new(AtomicBool::new(false));
        let mut progress_events = 0u32;
        let r1 = scan_library(&mut conn, &cache_dir, false, &cancel, |_| {
            progress_events += 1;
        })
        .unwrap();
        assert_eq!(r1.added, 2);
        assert_eq!(r1.decoded_count, 2);
        assert_eq!(r1.skipped, 0);
        assert_eq!(r1.playlists_imported, 1);
        assert!(!r1.cancelled);
        assert_eq!(progress_events, 2);

        let hr = query_tracks(&conn, &TrackFilter::HiRes, 0, 10).unwrap();
        assert_eq!(hr.total_count, 1);

        // Second incremental scan: G2 exit criterion ② — 0 decodes!
        let r2 = scan_library(&mut conn, &cache_dir, false, &cancel, |_| {}).unwrap();
        assert_eq!(r2.added, 0);
        assert_eq!(r2.updated, 0);
        assert_eq!(r2.skipped, 2);
        assert_eq!(
            r2.decoded_count, 0,
            "second unchanged incremental scan MUST decode 0 files"
        );

        // Pre-cancelled scan stops cleanly (G2 exit criterion ①)
        let pre_cancel = Arc::new(AtomicBool::new(true));
        let r3 = scan_library(&mut conn, &cache_dir, true, &pre_cancel, |_| {}).unwrap();
        assert!(r3.cancelled);
        assert_eq!(r3.decoded_count, 0);

        let _ = std::fs::remove_dir_all(&root_dir);
    }
}
