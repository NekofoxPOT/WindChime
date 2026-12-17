//! SQLite (WAL) media library storage, Schema v1 migrations, D9 multi-folder roots,
//! natural + Chinese Pinyin `sort_key`, and paginated SQL DAO for WindChime (铃音).

pub mod dao;
pub mod m3u;
pub mod scanner;
pub mod schema;
pub mod sort_key;

pub use dao::*;
pub use m3u::{import_m3u_file, is_m3u_path, parse_m3u_entries, M3uImportReport};
pub use scanner::{import_external_files, scan_library, ScanProgressSnapshot, ScanReport};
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
}

impl std::fmt::Display for LibraryError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            Self::Io(e) => write!(f, "library I/O error: {e}"),
            Self::Sql(e) => write!(f, "library SQLite error: {e}"),
            Self::UnsupportedSchemaVersion(v) => {
                write!(f, "unsupported database schema version: {v}")
            }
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
}
