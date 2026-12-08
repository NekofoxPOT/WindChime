//! Two-phase, strictly read-only, idempotent v0.8 legacy data migrator (D6, doc/08 §6.2–6.4).
//!
//! Only migrates the 4 irreplaceable user datasets (+ `web_ui` theme preferences):
//! 1. `like.json` (favorites path array -> `favorites` bound by `content_fingerprint`)
//! 2. `play_list.json` (queue path array -> `play_queue` preserving exact order)
//! 3. `audio_player.json` (`[index, ms, playMode, timedMode, status]` -> `app_kv` resume state)
//! 4. `config.json` (`[version, playerMode, dsdSupport, uiMode]` -> `audio.dsd_support` only)
//! 5. `web_ui/glass_ui/web_ui.json` (`[active_color, highlight, blur]` -> `app_kv`)
//!
//! The 8 legacy metadata/grouping cache JSONs are intentionally skipped and rebuilt by rescan.

use std::path::{Path, PathBuf};

use rusqlite::{params, Connection, OptionalExtension};
use serde::Serialize;
use windchime_library::{get_kv, normalize_file_path, set_kv};
use windchime_metadata::compute_content_fingerprint;

use crate::WindChimeError;

pub const KV_MIGRATION_DONE: &str = "migration_v08_done";
pub const KV_MIGRATION_HASH: &str = "migration_v08_source_hash";

#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct LegacyMigrationReport {
    pub dry_run: bool,
    pub already_completed: bool,
    pub favorites_found: u32,
    pub favorites_imported: u32,
    pub queue_found: u32,
    pub queue_imported: u32,
    pub playback_state_restored: bool,
    pub preferences_imported: u32,
    pub orphan_paths: Vec<String>,
    pub warnings: Vec<String>,
    pub source_hash: String,
}

#[derive(Debug, Default)]
struct ParsedLegacyBundle {
    favorites: Vec<String>,
    queue: Vec<String>,
    resume_index: Option<u32>,
    resume_position_ms: Option<u64>,
    play_mode: Option<String>,
    sleep_stop_after_current: Option<bool>,
    dsd_support: Option<bool>,
    active_color: Option<String>,
    highlight_buttons: Option<bool>,
    blur_intensity: Option<u32>,
    warnings: Vec<String>,
    source_hash: String,
}

/// Phase 1 (dry-run): inspects `legacy_dir` strictly read-only and returns a reconciliation report
/// without mutating SQLite or any file in `legacy_dir`.
pub fn dry_run_v08_migration(
    conn: &Connection,
    legacy_dir: &Path,
) -> Result<LegacyMigrationReport, WindChimeError> {
    let parsed = parse_legacy_dir_readonly(legacy_dir)?;
    let (fav_ok, mut orphans) = resolve_favorite_candidates(conn, &parsed.favorites)?;
    let (queue_ok, queue_orphans) = resolve_queue_candidates(conn, &parsed.queue)?;
    for orphan in queue_orphans {
        if !orphans.contains(&orphan) {
            orphans.push(orphan);
        }
    }

    let prefs_count = count_preferences(&parsed);
    let playback_ready = parsed.resume_index.is_some()
        || parsed.resume_position_ms.is_some()
        || parsed.play_mode.is_some();

    let already_done = is_already_migrated(conn, &parsed.source_hash)?;

    Ok(LegacyMigrationReport {
        dry_run: true,
        already_completed: already_done,
        favorites_found: parsed.favorites.len() as u32,
        favorites_imported: fav_ok.len() as u32,
        queue_found: parsed.queue.len() as u32,
        queue_imported: queue_ok.len() as u32,
        playback_state_restored: playback_ready,
        preferences_imported: prefs_count,
        orphan_paths: orphans,
        warnings: parsed.warnings,
        source_hash: parsed.source_hash,
    })
}

/// Phase 2 (execute): idempotently imports parsed legacy state into SQLite inside a single
/// transaction. Original files in `legacy_dir` are never modified.
pub fn execute_v08_migration(
    conn: &mut Connection,
    legacy_dir: &Path,
    report_output_path: Option<&Path>,
    now_ms: i64,
) -> Result<LegacyMigrationReport, WindChimeError> {
    let parsed = parse_legacy_dir_readonly(legacy_dir)?;

    if is_already_migrated(conn, &parsed.source_hash)? {
        return Ok(LegacyMigrationReport {
            dry_run: false,
            already_completed: true,
            favorites_found: parsed.favorites.len() as u32,
            favorites_imported: 0,
            queue_found: parsed.queue.len() as u32,
            queue_imported: 0,
            playback_state_restored: false,
            preferences_imported: 0,
            orphan_paths: Vec::new(),
            warnings: vec!["Migration already completed for this source_hash (no-op)".to_string()],
            source_hash: parsed.source_hash,
        });
    }

    let (fav_resolved, mut orphans) = resolve_favorite_candidates(conn, &parsed.favorites)?;
    let (queue_resolved, queue_orphans) = resolve_queue_candidates(conn, &parsed.queue)?;
    for orphan in queue_orphans {
        if !orphans.contains(&orphan) {
            orphans.push(orphan);
        }
    }

    let tx = conn
        .transaction()
        .map_err(|e| WindChimeError::Migration(e.to_string()))?;

    let mut fav_imported: u32 = 0;
    for fav in &fav_resolved {
        let changed = tx
            .execute(
                "INSERT OR IGNORE INTO favorites (content_fingerprint, last_track_id, fallback_path, created_at_ms)
                 VALUES (?1, ?2, ?3, ?4)",
                params![fav.fingerprint, fav.track_id, fav.path, now_ms],
            )
            .map_err(|e| WindChimeError::Migration(e.to_string()))?;
        if changed > 0 {
            fav_imported += 1;
        }
    }

    let mut queue_imported: u32 = 0;
    if !queue_resolved.is_empty() {
        tx.execute("DELETE FROM play_queue", [])
            .map_err(|e| WindChimeError::Migration(e.to_string()))?;
        for (pos, track_id) in queue_resolved.iter().enumerate() {
            tx.execute(
                "INSERT INTO play_queue (position, track_id) VALUES (?1, ?2)",
                params![pos as i64, track_id],
            )
            .map_err(|e| WindChimeError::Migration(e.to_string()))?;
            queue_imported += 1;
        }
    }

    let mut playback_restored = false;
    if let Some(idx) = parsed.resume_index {
        let clamped_idx = if queue_imported > 0 {
            idx.min(queue_imported - 1)
        } else {
            0
        };
        set_kv(
            &tx,
            "playback.resume_index",
            &clamped_idx.to_string(),
            now_ms,
        )
        .map_err(|e| WindChimeError::Migration(e.to_string()))?;
        playback_restored = true;
    }
    if let Some(ms) = parsed.resume_position_ms {
        set_kv(&tx, "playback.resume_position_ms", &ms.to_string(), now_ms)
            .map_err(|e| WindChimeError::Migration(e.to_string()))?;
        playback_restored = true;
    }
    if let Some(mode) = &parsed.play_mode {
        set_kv(&tx, "playback.play_mode", mode, now_ms)
            .map_err(|e| WindChimeError::Migration(e.to_string()))?;
        playback_restored = true;
    }
    if let Some(stop_after) = parsed.sleep_stop_after_current {
        set_kv(
            &tx,
            "playback.sleep_stop_after_current",
            if stop_after { "1" } else { "0" },
            now_ms,
        )
        .map_err(|e| WindChimeError::Migration(e.to_string()))?;
    }

    let mut prefs_imported: u32 = 0;
    if let Some(dsd) = parsed.dsd_support {
        set_kv(
            &tx,
            "audio.dsd_support",
            if dsd { "1" } else { "0" },
            now_ms,
        )
        .map_err(|e| WindChimeError::Migration(e.to_string()))?;
        prefs_imported += 1;
    }
    if let Some(color) = &parsed.active_color {
        set_kv(&tx, "ui.active_color", color, now_ms)
            .map_err(|e| WindChimeError::Migration(e.to_string()))?;
        prefs_imported += 1;
    }
    if let Some(highlight) = parsed.highlight_buttons {
        set_kv(
            &tx,
            "ui.highlight_buttons",
            if highlight { "1" } else { "0" },
            now_ms,
        )
        .map_err(|e| WindChimeError::Migration(e.to_string()))?;
        prefs_imported += 1;
    }
    if let Some(blur) = parsed.blur_intensity {
        set_kv(&tx, "ui.blur_intensity", &blur.to_string(), now_ms)
            .map_err(|e| WindChimeError::Migration(e.to_string()))?;
        prefs_imported += 1;
    }

    set_kv(&tx, KV_MIGRATION_DONE, "1", now_ms)
        .map_err(|e| WindChimeError::Migration(e.to_string()))?;
    set_kv(&tx, KV_MIGRATION_HASH, &parsed.source_hash, now_ms)
        .map_err(|e| WindChimeError::Migration(e.to_string()))?;

    tx.commit()
        .map_err(|e| WindChimeError::Migration(e.to_string()))?;

    let report = LegacyMigrationReport {
        dry_run: false,
        already_completed: false,
        favorites_found: parsed.favorites.len() as u32,
        favorites_imported: fav_imported,
        queue_found: parsed.queue.len() as u32,
        queue_imported,
        playback_state_restored: playback_restored,
        preferences_imported: prefs_imported,
        orphan_paths: orphans,
        warnings: parsed.warnings,
        source_hash: parsed.source_hash,
    };

    if let Some(out_path) = report_output_path {
        if let Ok(json) = serde_json::to_string_pretty(&report) {
            let _ = std::fs::write(out_path, json);
        }
    }

    Ok(report)
}

fn is_already_migrated(conn: &Connection, source_hash: &str) -> Result<bool, WindChimeError> {
    let done =
        get_kv(conn, KV_MIGRATION_DONE).map_err(|e| WindChimeError::Storage(e.to_string()))?;
    let stored_hash =
        get_kv(conn, KV_MIGRATION_HASH).map_err(|e| WindChimeError::Storage(e.to_string()))?;
    Ok(done.as_deref() == Some("1") && stored_hash.as_deref() == Some(source_hash))
}

fn count_preferences(parsed: &ParsedLegacyBundle) -> u32 {
    u32::from(parsed.dsd_support.is_some())
        + u32::from(parsed.active_color.is_some())
        + u32::from(parsed.highlight_buttons.is_some())
        + u32::from(parsed.blur_intensity.is_some())
}

fn parse_legacy_dir_readonly(legacy_dir: &Path) -> Result<ParsedLegacyBundle, WindChimeError> {
    if !legacy_dir.exists() {
        return Err(WindChimeError::NotFound(format!(
            "legacy data directory does not exist: {}",
            legacy_dir.display()
        )));
    }

    let mut bundle = ParsedLegacyBundle::default();
    let mut hasher = blake3::Hasher::new();

    // 1. like.json
    if let Some(path) = locate_first(legacy_dir, &["audio_player/like.json", "like.json"]) {
        if let Some(arr) =
            read_string_array_tolerant(&path, "like.json", &mut hasher, &mut bundle.warnings)
        {
            bundle.favorites = arr
                .into_iter()
                .map(|p| normalize_file_path(&p))
                .filter(|p| !p.is_empty())
                .collect();
        }
    }

    // 2. play_list.json
    if let Some(path) = locate_first(
        legacy_dir,
        &["audio_player/play_list.json", "play_list.json"],
    ) {
        if let Some(arr) =
            read_string_array_tolerant(&path, "play_list.json", &mut hasher, &mut bundle.warnings)
        {
            bundle.queue = arr
                .into_iter()
                .map(|p| normalize_file_path(&p))
                .filter(|p| !p.is_empty())
                .collect();
        }
    }

    // 3. audio_player.json -> [index, ms, playMode, timedMode, status]
    if let Some(path) = locate_first(
        legacy_dir,
        &["audio_player/audio_player.json", "audio_player.json"],
    ) {
        if let Some(arr) = read_string_array_tolerant(
            &path,
            "audio_player.json",
            &mut hasher,
            &mut bundle.warnings,
        ) {
            if arr.len() >= 5 {
                bundle.resume_index = arr[0].trim().parse::<u32>().ok();
                let is_complete = arr[4].trim().eq_ignore_ascii_case("complete");
                bundle.resume_position_ms = if is_complete {
                    Some(0)
                } else {
                    arr[1].trim().parse::<u64>().ok()
                };
                bundle.play_mode = Some(map_legacy_play_mode(arr[2].trim()).to_string());
                bundle.sleep_stop_after_current = Some(arr[3].trim().eq_ignore_ascii_case("true"));
            } else {
                bundle.warnings.push(format!(
                    "audio_player.json expected >=5 entries, got {}",
                    arr.len()
                ));
            }
        }
    }

    // 4. config.json -> [version, playerMode, dsdSupport, uiMode]
    if let Some(path) = locate_first(legacy_dir, &["config.json"]) {
        if let Some(arr) =
            read_string_array_tolerant(&path, "config.json", &mut hasher, &mut bundle.warnings)
        {
            if arr.len() >= 4 {
                bundle.dsd_support = Some(arr[2].trim().eq_ignore_ascii_case("true"));
                if arr[3].trim() != "0" {
                    bundle.warnings.push(format!(
                        "legacy uiMode='{}' ignored per D2 (downgraded to Liquid Glass 0)",
                        arr[3].trim()
                    ));
                }
            } else {
                bundle.warnings.push(format!(
                    "config.json expected >=4 entries, got {}",
                    arr.len()
                ));
            }
        }
    }

    // 5. web_ui.json -> [active_color, button_enable_active_color ('1'|'0'), blur_intensity]
    if let Some(path) = locate_first(
        legacy_dir,
        &[
            "web_ui/glass_ui/web_ui.json",
            "web_ui/web_ui.json",
            "web_ui.json",
        ],
    ) {
        if let Some(arr) =
            read_string_array_tolerant(&path, "web_ui.json", &mut hasher, &mut bundle.warnings)
        {
            if let Some(color) = arr.first().map(|s| s.trim()).filter(|s| !s.is_empty()) {
                bundle.active_color = Some(color.to_string());
            }
            if let Some(hl) = arr.get(1).map(|s| s.trim()) {
                bundle.highlight_buttons = Some(hl == "1" || hl.eq_ignore_ascii_case("true"));
            }
            if let Some(blur_raw) = arr.get(2).map(|s| s.trim()) {
                if let Ok(blur_val) = blur_raw.parse::<f64>() {
                    bundle.blur_intensity = Some(blur_val.round().clamp(0.0, 50.0) as u32);
                } else {
                    bundle
                        .warnings
                        .push(format!("web_ui.json invalid blur_intensity: '{blur_raw}'"));
                }
            }
        }
    }

    bundle.source_hash = hasher.finalize().to_hex().to_string();
    Ok(bundle)
}

fn locate_first(root: &Path, candidates: &[&str]) -> Option<PathBuf> {
    for rel in candidates {
        let p = root.join(rel);
        if p.is_file() {
            return Some(p);
        }
    }
    None
}

fn read_string_array_tolerant(
    path: &Path,
    label: &str,
    hasher: &mut blake3::Hasher,
    warnings: &mut Vec<String>,
) -> Option<Vec<String>> {
    let raw = match std::fs::read(path) {
        Ok(bytes) => bytes,
        Err(e) => {
            warnings.push(format!("failed to read {label}: {e}"));
            return None;
        }
    };

    hasher.update(label.as_bytes());
    hasher.update(&(raw.len() as u64).to_le_bytes());
    hasher.update(&raw);

    let text = match std::str::from_utf8(&raw) {
        Ok(s) => s,
        Err(_) => {
            warnings.push(format!("{label} contains invalid UTF-8 and was skipped"));
            return None;
        }
    };

    let value: serde_json::Value = match serde_json::from_str(text) {
        Ok(v) => v,
        Err(e) => {
            warnings.push(format!("{label} has malformed JSON ({e}) and was skipped"));
            return None;
        }
    };

    let Some(arr) = value.as_array() else {
        warnings.push(format!("{label} root JSON value is not an array"));
        return None;
    };

    let mut out = Vec::with_capacity(arr.len());
    for item in arr {
        match item {
            serde_json::Value::String(s) => out.push(s.clone()),
            serde_json::Value::Number(n) => out.push(n.to_string()),
            serde_json::Value::Bool(b) => out.push(b.to_string()),
            _ => warnings.push(format!("{label} skipped non-scalar element")),
        }
    }
    Some(out)
}

fn map_legacy_play_mode(raw: &str) -> &'static str {
    match raw {
        "0" => "single_loop",
        "1" => "list_loop",
        "3" => "shuffle",
        _ => "sequential",
    }
}

struct ResolvedFavorite {
    fingerprint: String,
    track_id: Option<i64>,
    path: String,
}

fn resolve_favorite_candidates(
    conn: &Connection,
    paths: &[String],
) -> Result<(Vec<ResolvedFavorite>, Vec<String>), WindChimeError> {
    let mut resolved = Vec::new();
    let mut orphans = Vec::new();

    for path in paths {
        let db_hit: Option<(i64, String)> = conn
            .query_row(
                "SELECT id, content_fingerprint FROM tracks WHERE path = ?1",
                params![path],
                |r| Ok((r.get(0)?, r.get(1)?)),
            )
            .optional()
            .map_err(|e| WindChimeError::Storage(e.to_string()))?;

        if let Some((tid, fp)) = db_hit {
            resolved.push(ResolvedFavorite {
                fingerprint: fp,
                track_id: Some(tid),
                path: path.clone(),
            });
            continue;
        }

        // Fallback: if file exists on disk even before scan, compute content fingerprint directly
        let fs_path = Path::new(path);
        if fs_path.is_file() {
            if let Ok(fp) = compute_content_fingerprint(fs_path) {
                resolved.push(ResolvedFavorite {
                    fingerprint: fp.to_hex(),
                    track_id: None,
                    path: path.clone(),
                });
                continue;
            }
        }

        orphans.push(path.clone());
    }

    Ok((resolved, orphans))
}

fn resolve_queue_candidates(
    conn: &Connection,
    paths: &[String],
) -> Result<(Vec<i64>, Vec<String>), WindChimeError> {
    let mut resolved = Vec::new();
    let mut orphans = Vec::new();

    for path in paths {
        let db_hit: Option<i64> = conn
            .query_row(
                "SELECT id FROM tracks WHERE path = ?1",
                params![path],
                |r| r.get(0),
            )
            .optional()
            .map_err(|e| WindChimeError::Storage(e.to_string()))?;

        if let Some(tid) = db_hit {
            resolved.push(tid);
        } else {
            orphans.push(path.clone());
        }
    }

    Ok((resolved, orphans))
}

#[cfg(test)]
mod tests {
    use super::*;
    use windchime_library::{
        init_database, query_tracks, upsert_track, AudioFormat, TrackFilter, UpsertTrackInput,
    };

    fn seed_track(conn: &Connection, path: &str, title: &str, fp: &str) -> i64 {
        let norm = normalize_file_path(path);
        let parent = norm.rsplit_once('/').map(|(p, _)| p).unwrap_or("");
        let fname = norm.rsplit_once('/').map(|(_, f)| f).unwrap_or(&norm);
        upsert_track(
            conn,
            &UpsertTrackInput {
                path: norm.clone(),
                source_type: "library".into(),
                root_dir: "/music".into(),
                parent_dir: parent.into(),
                file_name: fname.into(),
                file_size: 1024,
                mtime_ms: 100,
                inode: None,
                content_fingerprint: fp.into(),
                format: AudioFormat::Flac,
                codec: "flac".into(),
                channels: 2,
                sample_rate_hz: 96_000,
                bit_depth: 24,
                bitrate_bps: 2_400_000,
                duration_ms: 200_000,
                title: title.into(),
                artist_display: "NekoFox".into(),
                explicit_artists: Vec::new(),
                album_name: "WindChime".into(),
                album_artist: "NekoFox".into(),
                genre: "ACG".into(),
                track_number: None,
                disc_number: None,
                year: None,
                cover_hash: None,
                has_embedded_lyrics: false,
                last_seen_gen: 1,
                added_at_ms: 100,
            },
        )
        .unwrap()
    }

    fn temp_fixture_dir(name: &str) -> PathBuf {
        let dir =
            std::env::temp_dir().join(format!("windchime_migrate_{name}_{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        dir
    }

    #[test]
    fn fixture_1_normal_reconciles_all_four_datasets_and_is_idempotent() {
        let legacy = temp_fixture_dir("normal");
        std::fs::create_dir_all(legacy.join("audio_player")).unwrap();
        std::fs::create_dir_all(legacy.join("web_ui/glass_ui")).unwrap();

        let mut conn = Connection::open_in_memory().unwrap();
        init_database(&mut conn).unwrap();
        let t1 = seed_track(&conn, "/music/a.flac", "Alpha", "fp_a");
        let t2 = seed_track(&conn, "/music/b.flac", "Beta", "fp_b");

        std::fs::write(
            legacy.join("audio_player/like.json"),
            r#"["/music/a.flac", "/music/missing_orphan.flac"]"#,
        )
        .unwrap();
        std::fs::write(
            legacy.join("audio_player/play_list.json"),
            r#"["/music/b.flac", "/music/a.flac"]"#,
        )
        .unwrap();
        std::fs::write(
            legacy.join("audio_player/audio_player.json"),
            r#"["1", "95000", "3", "true", "paused"]"#,
        )
        .unwrap();
        std::fs::write(
            legacy.join("config.json"),
            r#"["0.8", "true", "true", "2"]"#,
        )
        .unwrap();
        std::fs::write(
            legacy.join("web_ui/glass_ui/web_ui.json"),
            r##"["#F4C6CE", "1", "10"]"##,
        )
        .unwrap();

        // Phase 1: dry-run leaves DB untouched
        let dry = dry_run_v08_migration(&conn, &legacy).unwrap();
        assert!(dry.dry_run);
        assert_eq!(dry.favorites_found, 2);
        assert_eq!(dry.favorites_imported, 1);
        assert_eq!(dry.queue_imported, 2);
        assert_eq!(dry.preferences_imported, 4);
        assert_eq!(dry.orphan_paths, vec!["/music/missing_orphan.flac"]);
        assert_eq!(
            query_tracks(&conn, &TrackFilter::Favorites, 0, 10)
                .unwrap()
                .total_count,
            0
        );

        // Phase 2: execute reconciles favorites, queue order, resume position, and UI preferences
        let report_file = legacy.join("_out_report.json");
        let exec = execute_v08_migration(&mut conn, &legacy, Some(&report_file), 5_000).unwrap();
        assert!(!exec.dry_run);
        assert!(!exec.already_completed);
        assert_eq!(exec.favorites_imported, 1);
        assert_eq!(exec.queue_imported, 2);
        assert!(exec.playback_state_restored);
        assert_eq!(exec.preferences_imported, 4);
        assert!(report_file.is_file());

        // Verify exact queue order: [t2, t1]
        let queue_ids: Vec<i64> = {
            let mut stmt = conn
                .prepare("SELECT track_id FROM play_queue ORDER BY position ASC")
                .unwrap();
            stmt.query_map([], |r| r.get(0))
                .unwrap()
                .map(Result::unwrap)
                .collect()
        };
        assert_eq!(queue_ids, vec![t2, t1]);

        assert_eq!(
            get_kv(&conn, "playback.resume_index").unwrap().as_deref(),
            Some("1")
        );
        assert_eq!(
            get_kv(&conn, "playback.resume_position_ms")
                .unwrap()
                .as_deref(),
            Some("95000")
        );
        assert_eq!(
            get_kv(&conn, "playback.play_mode").unwrap().as_deref(),
            Some("shuffle")
        );
        assert_eq!(
            get_kv(&conn, "ui.active_color").unwrap().as_deref(),
            Some("#F4C6CE")
        );
        assert_eq!(
            get_kv(&conn, "ui.highlight_buttons").unwrap().as_deref(),
            Some("1")
        );
        assert_eq!(
            get_kv(&conn, "ui.blur_intensity").unwrap().as_deref(),
            Some("10")
        );

        // Idempotency: running a second time yields 0 mutations
        let second = execute_v08_migration(&mut conn, &legacy, None, 6_000).unwrap();
        assert!(second.already_completed);
        assert_eq!(second.favorites_imported, 0);
        assert_eq!(second.queue_imported, 0);

        let _ = std::fs::remove_dir_all(&legacy);
    }

    #[test]
    fn fixture_2_corrupt_json_and_invalid_utf8_never_crash_and_preserve_intact_files() {
        let legacy = temp_fixture_dir("corrupt");
        std::fs::create_dir_all(legacy.join("audio_player")).unwrap();

        let mut conn = Connection::open_in_memory().unwrap();
        init_database(&mut conn).unwrap();

        // Truncated JSON in like.json, invalid UTF-8 in play_list.json, valid web_ui.json + complete status
        std::fs::write(legacy.join("audio_player/like.json"), b"[\"/music/broken").unwrap();
        std::fs::write(
            legacy.join("audio_player/play_list.json"),
            [0xFF, 0xFE, 0x00],
        )
        .unwrap();
        std::fs::write(
            legacy.join("audio_player/audio_player.json"),
            r#"["0", "12345", "1", "false", "complete"]"#,
        )
        .unwrap();
        std::fs::write(legacy.join("web_ui.json"), r##"["#AABBCC", "0", "25"]"##).unwrap();

        let exec = execute_v08_migration(&mut conn, &legacy, None, 1_000).unwrap();
        assert_eq!(exec.favorites_imported, 0);
        assert_eq!(exec.queue_imported, 0);
        assert!(
            exec.warnings.len() >= 2,
            "must record warnings for corrupt JSON & invalid UTF-8"
        );
        // "complete" status MUST reset resume_position_ms to 0 (doc/08 §6.2)
        assert_eq!(
            get_kv(&conn, "playback.resume_position_ms")
                .unwrap()
                .as_deref(),
            Some("0")
        );
        assert_eq!(
            get_kv(&conn, "ui.active_color").unwrap().as_deref(),
            Some("#AABBCC")
        );
        assert_eq!(
            get_kv(&conn, "ui.blur_intensity").unwrap().as_deref(),
            Some("25")
        );

        let _ = std::fs::remove_dir_all(&legacy);
    }

    #[test]
    fn fixture_3_empty_directory_migrates_cleanly_with_zero_counts() {
        let legacy = temp_fixture_dir("empty");
        let mut conn = Connection::open_in_memory().unwrap();
        init_database(&mut conn).unwrap();

        let dry = dry_run_v08_migration(&conn, &legacy).unwrap();
        assert_eq!(dry.favorites_found, 0);
        assert_eq!(dry.queue_found, 0);
        assert!(dry.warnings.is_empty());

        let exec = execute_v08_migration(&mut conn, &legacy, None, 1_000).unwrap();
        assert!(!exec.already_completed);
        assert_eq!(exec.favorites_imported, 0);
        assert_eq!(exec.preferences_imported, 0);

        let _ = std::fs::remove_dir_all(&legacy);
    }
}
