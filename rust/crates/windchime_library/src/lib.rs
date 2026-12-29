//! SQLite (WAL) media library storage, Schema v2 migrations, D9 multi-folder roots,
//! natural + Chinese Pinyin `sort_key`, and paginated SQL DAO for WindChime (铃音).

pub mod backup;
pub mod dao;
pub mod m3u;
pub mod scanner;
pub mod schema;
pub mod sort_key;

pub use backup::{export_nwce_backup, import_nwce_backup, sha256_hex, NwceBackupReport};
pub use dao::*;
pub use m3u::{
    export_playlist_m3u, import_m3u_as_internal, import_m3u_file, is_m3u_path, parse_m3u_entries,
    M3uImportReport,
};
pub use scanner::{scan_library, ScanProgressSnapshot, ScanReport};
pub use schema::{init_database, open_database, SCHEMA_VERSION, SORT_KEY_VERSION};
pub use sort_key::compute_sort_key;
pub use windchime_metadata::{AudioFormat, ContentFingerprint, QualityBadge, TrackMetadata};
pub use windchime_visual::{CoverPalette, CoverTier};

/// Kind of configured local music root folder (D9 multi-folder revision).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum LibraryRootKind {
    /// User-selected local folder (arbitrary multi-folder management).
    UserFolder,
    /// Optional legacy `Download/铃音` shortcut / migration compatibility source.
    LegacyDownloadDir,
    /// Internal sandbox directory for externally imported single tracks.
    ImportedSandbox,
}

impl LibraryRootKind {
    pub const fn as_str(&self) -> &'static str {
        match self {
            Self::UserFolder => "user_folder",
            Self::LegacyDownloadDir => "legacy_download_dir",
            Self::ImportedSandbox => "imported_sandbox",
        }
    }

    pub fn parse(raw: &str) -> Self {
        match raw {
            "legacy_download_dir" => Self::LegacyDownloadDir,
            "imported_sandbox" => Self::ImportedSandbox,
            _ => Self::UserFolder,
        }
    }
}

/// Row representation of `library_roots`.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct LibraryRoot {
    pub id: i64,
    pub path: String,
    pub display_name: String,
    pub kind: LibraryRootKind,
    pub enabled: bool,
    pub added_at_ms: i64,
}

/// Errors emitted by `windchime_library`.
#[derive(Debug)]
pub enum LibraryError {
    Io(std::io::Error),
    Sql(rusqlite::Error),
    UnsupportedSchemaVersion(i32),
    InvalidBackup(String),
}

impl std::fmt::Display for LibraryError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            Self::Io(e) => write!(f, "library I/O error: {e}"),
            Self::Sql(e) => write!(f, "library SQLite error: {e}"),
            Self::UnsupportedSchemaVersion(v) => {
                write!(f, "unsupported database schema version: {v}")
            }
            Self::InvalidBackup(msg) => write!(f, "invalid backup file: {msg}"),
        }
    }
}

impl std::error::Error for LibraryError {}

impl From<std::io::Error> for LibraryError {
    fn from(value: std::io::Error) -> Self {
        Self::Io(value)
    }
}

impl From<rusqlite::Error> for LibraryError {
    fn from(value: rusqlite::Error) -> Self {
        Self::Sql(value)
    }
}

#[cfg(test)]
mod tests {
    use std::time::Instant;

    use rusqlite::Connection;

    use super::*;

    fn sample_track(
        path: &str,
        title: &str,
        artist: &str,
        album: &str,
        audio: (AudioFormat, u32, u16),
        fp: &str,
    ) -> UpsertTrackInput {
        let (format, sr, bits) = audio;
        let normalized = normalize_file_path(path);
        let parent = normalized
            .rsplit_once('/')
            .map(|(p, _)| p.to_string())
            .unwrap_or_default();
        let file_name = normalized
            .rsplit_once('/')
            .map(|(_, f)| f.to_string())
            .unwrap_or_else(|| normalized.clone());

        UpsertTrackInput {
            path: normalized,
            source_type: "library".to_string(),
            root_dir: "/music".to_string(),
            parent_dir: parent,
            file_name,
            file_size: 1024 * 1024,
            mtime_ms: 1_700_000_000,
            inode: None,
            content_fingerprint: fp.to_string(),
            format,
            codec: format.as_str().to_string(),
            channels: 2,
            sample_rate_hz: sr,
            bit_depth: bits,
            bitrate_bps: 1_411_000,
            duration_ms: 210_000,
            title: title.to_string(),
            artist_display: artist.to_string(),
            explicit_artists: Vec::new(),
            album_name: album.to_string(),
            album_artist: artist.to_string(),
            genre: "Anime".to_string(),
            track_number: Some(1),
            disc_number: Some(1),
            year: Some(2025),
            cover_hash: None,
            has_embedded_lyrics: false,
            last_seen_gen: 1,
            added_at_ms: 1_000,
        }
    }

    #[test]
    fn schema_bootstrap_is_idempotent_and_manages_multiple_roots() {
        let mut conn = Connection::open_in_memory().expect("in-memory sqlite should open");
        init_database(&mut conn).expect("first init should succeed");
        init_database(&mut conn).expect("second init should be idempotent");

        let version: i32 = conn
            .query_row("PRAGMA user_version;", [], |row| row.get(0))
            .expect("user_version query");
        assert_eq!(version, SCHEMA_VERSION);

        let sort_ver = get_kv(&conn, "sort_key_version").unwrap();
        assert_eq!(sort_ver.as_deref(), Some("1"));

        let id1 = upsert_library_root(
            &conn,
            "/storage/emulated/0/Music/Lossless",
            "Lossless",
            LibraryRootKind::UserFolder,
            1_000,
        )
        .unwrap();
        let id2 = upsert_library_root(
            &conn,
            "/storage/emulated/0/Download/铃音",
            "铃音旧目录",
            LibraryRootKind::LegacyDownloadDir,
            2_000,
        )
        .unwrap();
        assert_ne!(id1, id2);
        assert_eq!(list_library_roots(&conn).unwrap().len(), 2);
    }

    #[test]
    fn favorite_survives_track_rename_via_content_fingerprint_and_artist_splits() {
        let mut conn = Connection::open_in_memory().unwrap();
        init_database(&mut conn).unwrap();

        let id1 = upsert_track(
            &conn,
            &sample_track(
                "/music/album/01.flac",
                "夜曲",
                "周杰伦 / 费玉清",
                "十一月的萧邦",
                (AudioFormat::Flac, 96_000, 24),
                "fp_nocturne_001",
            ),
        )
        .unwrap();

        assert_eq!(toggle_favorite(&conn, id1, 10_000).unwrap(), Some(true));
        let favs = query_tracks(&conn, &TrackFilter::Favorites, 0, 20).unwrap();
        assert_eq!(favs.total_count, 1);

        // Simulate moving/renaming the file on disk (new path, same content_fingerprint)
        conn.execute("DELETE FROM tracks WHERE id = ?1", [id1])
            .unwrap();
        let id2 = upsert_track(
            &conn,
            &sample_track(
                "/music/renamed/nocturne_hi_res.flac",
                "夜曲",
                "周杰伦 / 费玉清",
                "十一月的萧邦",
                (AudioFormat::Flac, 96_000, 24),
                "fp_nocturne_001",
            ),
        )
        .unwrap();
        assert_ne!(id1, id2);

        let detail = get_track_detail(&conn, id2).unwrap().unwrap();
        assert!(
            detail.is_favorite,
            "favorite must survive rename via content_fingerprint"
        );
        assert_eq!(detail.artists, vec!["费玉清", "周杰伦"]);
        assert_eq!(detail.quality_badge, QualityBadge::HiRes);

        // Verify search (D7)
        let search = search_tracks(&conn, "萧邦", 0, 20).unwrap();
        assert_eq!(search.total_count, 1);
        assert_eq!(search.items[0].id, id2);
    }

    #[test]
    fn five_thousand_tracks_paginated_group_and_search_queries_finish_under_100ms() {
        let mut conn = Connection::open_in_memory().unwrap();
        init_database(&mut conn).unwrap();

        {
            let tx = conn.transaction().unwrap();
            for i in 0..5_000 {
                let format = if i % 20 == 0 {
                    AudioFormat::Dsf
                } else {
                    AudioFormat::Flac
                };
                let (sr, bits) = if format.is_dsd() {
                    (2_822_400, 1)
                } else if i % 4 == 0 {
                    (96_000, 24)
                } else {
                    (44_100, 16)
                };
                let input = sample_track(
                    &format!("/music/folder_{}/track_{i}.{}", i % 25, format.as_str()),
                    &format!("Track {i}"),
                    &format!("Artist {}", i % 100),
                    &format!("Album {}", i % 200),
                    (format, sr, bits),
                    &format!("fp_{i:08}"),
                );
                upsert_track(&tx, &input).unwrap();
            }
            tx.commit().unwrap();
        }

        let start = Instant::now();
        let groups = query_groups(&conn, GroupKind::Album, 0, 50).unwrap();
        let dsd = query_tracks(&conn, &TrackFilter::Dsd, 0, 50).unwrap();
        let search = search_tracks(&conn, "Track 42", 0, 50).unwrap();
        let elapsed = start.elapsed();

        assert_eq!(groups.total_count, 200);
        assert_eq!(groups.items.len(), 50);
        assert!(groups.has_more);
        assert_eq!(dsd.total_count, 250);
        assert!(search.total_count >= 1);
        assert!(
            elapsed.as_millis() < 100,
            "G2 performance budget exceeded: queries took {}ms (limit <100ms)",
            elapsed.as_millis()
        );
    }

    #[test]
    fn schema_v1_migrates_idempotently_to_v2_and_backfills_playlist_kind() {
        let mut conn = Connection::open_in_memory().unwrap();
        conn.execute_batch(
            "CREATE TABLE app_kv (key TEXT PRIMARY KEY, value TEXT NOT NULL, updated_at INTEGER NOT NULL DEFAULT 0);
             CREATE TABLE covers (
                 cover_hash TEXT PRIMARY KEY,
                 thumb_path TEXT NOT NULL,
                 medium_path TEXT NOT NULL,
                 avg_light INTEGER NOT NULL,
                 primary_color_argb INTEGER NOT NULL,
                 dominant_1_argb INTEGER NOT NULL,
                 dominant_2_argb INTEGER NOT NULL,
                 dominant_3_argb INTEGER NOT NULL
             );
             CREATE TABLE playlists (
                 id INTEGER PRIMARY KEY AUTOINCREMENT,
                 name TEXT NOT NULL,
                 sort_key TEXT NOT NULL,
                 source_path TEXT UNIQUE,
                 parent_dir TEXT NOT NULL DEFAULT '',
                 mtime_ms INTEGER
             );
             INSERT INTO playlists (name, sort_key, source_path, parent_dir) VALUES ('UserFav', 'userfav', NULL, '');
             INSERT INTO playlists (name, sort_key, source_path, parent_dir) VALUES ('DiskList', 'disklist', '/music/小月库/list.m3u8', '/music/小月库');
             PRAGMA user_version = 1;",
        )
        .unwrap();

        init_database(&mut conn).unwrap();
        init_database(&mut conn).unwrap();

        let version: i32 = conn
            .query_row("PRAGMA user_version;", [], |row| row.get(0))
            .unwrap();
        assert_eq!(version, 2);

        let lists = list_playlists(&conn).unwrap();
        assert_eq!(lists.len(), 2);
        assert_eq!(lists[0].name, "UserFav");
        assert_eq!(lists[0].kind, PlaylistKind::Internal);
        assert_eq!(lists[0].source_label, None);
        assert_eq!(lists[1].name, "DiskList");
        assert_eq!(lists[1].kind, PlaylistKind::External);
        assert_eq!(lists[1].source_label.as_deref(), Some("小月库"));
    }

    #[test]
    fn internal_playlist_crud_and_m3u8_roundtrip_work_cleanly() {
        let mut conn = Connection::open_in_memory().unwrap();
        init_database(&mut conn).unwrap();

        let t1 = upsert_track(
            &conn,
            &sample_track(
                "/music/a/01.flac",
                "Song A",
                "Artist A",
                "Album A",
                (AudioFormat::Flac, 44_100, 16),
                "fp_pl_a",
            ),
        )
        .unwrap();
        let t2 = upsert_track(
            &conn,
            &sample_track(
                "/music/a/02.flac",
                "Song B",
                "Artist B",
                "Album B",
                (AudioFormat::Flac, 48_000, 24),
                "fp_pl_b",
            ),
        )
        .unwrap();

        let created = create_internal_playlist(&conn, "通勤歌单", 1_000).unwrap();
        assert_eq!(created.kind, PlaylistKind::Internal);
        assert!(add_track_to_playlist(&conn, created.id, t1, 1_100).unwrap());
        assert!(
            !add_track_to_playlist(&conn, created.id, t1, 1_200).unwrap(),
            "duplicate track must be rejected"
        );
        assert!(add_track_to_playlist(&conn, created.id, t2, 1_300).unwrap());
        assert!(rename_internal_playlist(&conn, created.id, "深夜漫步", 1_400).unwrap());
        assert!(remove_track_from_playlist(&conn, created.id, t1, 1_500).unwrap());

        let tmp_abs =
            std::env::temp_dir().join(format!("wc_m3u_abs_{}.m3u", std::process::id()));
        let exported =
            export_playlist_m3u(&conn, created.id, &tmp_abs, false, None).unwrap();
        assert_eq!(exported, 1);
        let abs_text = std::fs::read_to_string(&tmp_abs).unwrap();
        assert_eq!(abs_text, "/music/a/02.flac\n");
        assert!(!abs_text.contains('#'), "exported .m3u must not contain comments");

        let tmp_rel =
            std::env::temp_dir().join(format!("wc_m3u_rel_{}.m3u", std::process::id()));
        let exported_rel = export_playlist_m3u(
            &conn,
            created.id,
            &tmp_rel,
            true,
            Some(std::path::Path::new("/music")),
        )
        .unwrap();
        assert_eq!(exported_rel, 1);
        let rel_text = std::fs::read_to_string(&tmp_rel).unwrap();
        assert_eq!(rel_text, "a/02.flac\n");
        assert!(!rel_text.contains('#'), "exported .m3u must not contain comments");

        let imported = import_m3u_as_internal(&conn, &tmp_abs, Some("导入歌单"), 1_600).unwrap();
        assert_eq!(imported.matched_tracks, 1);
        assert_eq!(imported.name, "导入歌单");

        assert!(delete_internal_playlist(&conn, created.id).unwrap());
        let all = list_playlists(&conn).unwrap();
        assert_eq!(all.len(), 1);
        assert_eq!(all[0].id, imported.playlist_id);
        assert_eq!(all[0].kind, PlaylistKind::Internal);

        // Deleting t2 removes orphan favorite too
        assert_eq!(toggle_favorite(&conn, t2, 1_700).unwrap(), Some(true));
        let deleted_path = delete_track_by_id(&conn, t2).unwrap();
        assert_eq!(deleted_path.as_deref(), Some("/music/a/02.flac"));
        let fav_cnt: i64 = conn
            .query_row("SELECT COUNT(*) FROM favorites", [], |r| r.get(0))
            .unwrap();
        assert_eq!(fav_cnt, 0);

        let _ = std::fs::remove_file(&tmp_abs);
        let _ = std::fs::remove_file(&tmp_rel);
    }

    #[test]
    fn grouped_search_matches_all_six_scopes_and_meets_budget() {
        let mut conn = Connection::open_in_memory().unwrap();
        init_database(&mut conn).unwrap();

        let tid = upsert_track(
            &conn,
            &sample_track(
                "/music/SakuraFolder/01_sakura.flac",
                "Sakura Breeze",
                "Sakura Artist",
                "Sakura Album",
                (AudioFormat::Flac, 96_000, 24),
                "fp_sakura_1",
            ),
        )
        .unwrap();
        // Also update genre for match coverage
        conn.execute("UPDATE tracks SET genre = 'SakuraPop' WHERE id = ?1", [tid])
            .unwrap();
        let pl = create_internal_playlist(&conn, "Sakura Favorites", 1_000).unwrap();
        add_track_to_playlist(&conn, pl.id, tid, 1_001).unwrap();

        let grouped = search_library_grouped(&conn, "Sakura", 20).unwrap();
        assert_eq!(grouped.tracks.len(), 1);
        assert_eq!(grouped.playlists.len(), 1);
        assert_eq!(grouped.playlists[0].first_track_id, Some(tid));
        assert_eq!(grouped.albums.len(), 1);
        assert_eq!(grouped.artists.len(), 1);
        assert_eq!(grouped.album_artists.len(), 1);
        assert_eq!(grouped.genres.len(), 1);
        assert_eq!(grouped.folders.len(), 1);
        assert_eq!(grouped.folders[0].title, "SakuraFolder");

        // W40 #8 / W42: Searching strictly by track title returns containing scopes WITH matched_tracks!
        let by_title = search_library_grouped(&conn, "Sakura Breeze", 20).unwrap();
        assert_eq!(by_title.tracks.len(), 1);
        assert_eq!(by_title.playlists.len(), 1);
        assert_eq!(by_title.playlists[0].first_track_id, Some(tid));
        assert_eq!(by_title.playlists[0].matched_tracks.len(), 1);
        assert_eq!(
            by_title.playlists[0].matched_tracks[0].title,
            "Sakura Breeze"
        );
        assert_eq!(by_title.albums.len(), 1);
        assert_eq!(by_title.albums[0].matched_tracks.len(), 1);
        assert_eq!(by_title.artists.len(), 1);
        assert_eq!(by_title.artists[0].matched_tracks.len(), 1);
        assert_eq!(by_title.album_artists.len(), 1);
        assert_eq!(by_title.album_artists[0].matched_tracks.len(), 1);
        assert_eq!(by_title.genres.len(), 1);
        assert_eq!(by_title.genres[0].matched_tracks.len(), 1);
        assert_eq!(by_title.folders.len(), 1);
        assert_eq!(by_title.folders[0].matched_tracks.len(), 1);

        // Performance check across 5,000 tracks
        {
            let tx = conn.transaction().unwrap();
            for i in 0..5_000 {
                let input = sample_track(
                    &format!("/music/f_{}/song_{i}.flac", i % 20),
                    &format!("Song {i}"),
                    &format!("Singer {}", i % 80),
                    &format!("LP {}", i % 150),
                    (AudioFormat::Flac, 44_100, 16),
                    &format!("fp_gs_{i:06}"),
                );
                upsert_track(&tx, &input).unwrap();
            }
            tx.commit().unwrap();
        }
        let started = Instant::now();
        let res = search_library_grouped(&conn, "Song 42", 30).unwrap();
        let elapsed_ms = started.elapsed().as_millis();
        assert!(!res.tracks.is_empty());
        assert!(
            elapsed_ms < 100,
            "grouped search on 5k tracks took {elapsed_ms}ms (limit <100ms)"
        );
    }

    #[test]
    fn library_root_stats_aggregates_tracks_playlists_and_bytes() {
        let mut conn = Connection::open_in_memory().unwrap();
        init_database(&mut conn).unwrap();
        upsert_library_root(
            &conn,
            "/music/root_a",
            "Root A",
            LibraryRootKind::UserFolder,
            100,
        )
        .unwrap();
        upsert_library_root(
            &conn,
            "/music/root_b",
            "Root B",
            LibraryRootKind::UserFolder,
            101,
        )
        .unwrap();

        let mut t1 = sample_track(
            "/music/root_a/sub/a.flac",
            "Track A",
            "Artist",
            "Album",
            (AudioFormat::Flac, 96_000, 24),
            "fp_root_a_1",
        );
        t1.root_dir = "/music/root_a".to_string();
        t1.file_size = 10_000;
        let mut t2 = sample_track(
            "/music/root_a/b.flac",
            "Track B",
            "Artist",
            "Album",
            (AudioFormat::Flac, 44_100, 16),
            "fp_root_a_2",
        );
        t2.root_dir = "/music/root_a".to_string();
        t2.file_size = 25_000;
        upsert_track(&conn, &t1).unwrap();
        upsert_track(&conn, &t2).unwrap();

        conn.execute(
            "INSERT INTO playlists (name, sort_key, kind, source_path, parent_dir)
             VALUES ('Mix', 'mix', 'external', '/music/root_a/sub/mix.m3u', '/music/root_a/sub')",
            [],
        )
        .unwrap();

        let stats = list_library_root_stats(&conn).unwrap();
        assert_eq!(stats.len(), 2);
        assert_eq!(stats[0].display_name, "Root A");
        assert_eq!(stats[0].track_count, 2);
        assert_eq!(stats[0].external_playlist_count, 1);
        assert_eq!(stats[0].total_size_bytes, 35_000);
        assert_eq!(stats[1].track_count, 0);
        assert_eq!(stats[1].external_playlist_count, 0);
        assert_eq!(stats[1].total_size_bytes, 0);
    }
}
