//! SQLite (WAL) Schema v1 DDL and idempotent `PRAGMA user_version` migration runner
//! (doc/05 §2.2 + doc/08 §6.1 + D9 multi-folder roots).

use std::path::Path;

use rusqlite::Connection;

use crate::LibraryError;

/// Current SQLite `PRAGMA user_version` managed by [`init_database`].
pub const SCHEMA_VERSION: i32 = 1;

/// Monotonic sort-key algorithm version persisted in `app_kv` (doc/08 §6.1).
pub const SORT_KEY_VERSION: i64 = 1;

const SCHEMA_V1_DDL: &str = r#"
CREATE TABLE IF NOT EXISTS app_kv (
    key        TEXT PRIMARY KEY,
    value      TEXT NOT NULL,
    updated_at INTEGER NOT NULL DEFAULT 0
);

CREATE TABLE IF NOT EXISTS library_roots (
    id           INTEGER PRIMARY KEY AUTOINCREMENT,
    path         TEXT NOT NULL UNIQUE,
    display_name TEXT NOT NULL,
    kind         TEXT NOT NULL,
    enabled      INTEGER NOT NULL DEFAULT 1,
    added_at_ms  INTEGER NOT NULL DEFAULT 0
);

CREATE TABLE IF NOT EXISTS covers (
    cover_hash         TEXT PRIMARY KEY,
    thumb_path         TEXT NOT NULL,
    medium_path        TEXT NOT NULL,
    avg_light          INTEGER NOT NULL,
    primary_color_argb INTEGER NOT NULL,
    dominant_1_argb    INTEGER NOT NULL,
    dominant_2_argb    INTEGER NOT NULL,
    dominant_3_argb    INTEGER NOT NULL
);

CREATE TABLE IF NOT EXISTS tracks (
    id                    INTEGER PRIMARY KEY AUTOINCREMENT,
    path                  TEXT NOT NULL UNIQUE,
    source_type           TEXT NOT NULL DEFAULT 'library',
    root_dir              TEXT NOT NULL,
    parent_dir            TEXT NOT NULL,
    file_name             TEXT NOT NULL,
    file_size             INTEGER NOT NULL DEFAULT 0,
    mtime_ms              INTEGER NOT NULL DEFAULT 0,
    inode                 INTEGER,
    content_fingerprint   TEXT NOT NULL,
    format                TEXT NOT NULL,
    codec                 TEXT NOT NULL,
    channels              INTEGER NOT NULL DEFAULT 2,
    sample_rate           INTEGER NOT NULL DEFAULT 44100,
    bit_depth             INTEGER NOT NULL DEFAULT 16,
    bitrate_bps           INTEGER NOT NULL DEFAULT 0,
    duration_ms           INTEGER NOT NULL DEFAULT 0,
    is_lossless           INTEGER NOT NULL DEFAULT 0,
    is_hires              INTEGER NOT NULL DEFAULT 0,
    is_dsd                INTEGER NOT NULL DEFAULT 0,
    title                 TEXT NOT NULL,
    title_sort_key        TEXT NOT NULL,
    artist_display        TEXT NOT NULL,
    album_name            TEXT NOT NULL,
    album_sort_key        TEXT NOT NULL,
    album_artist          TEXT NOT NULL,
    album_artist_sort_key TEXT NOT NULL,
    genre                 TEXT NOT NULL,
    genre_sort_key        TEXT NOT NULL,
    track_number          INTEGER,
    disc_number           INTEGER,
    year                  INTEGER,
    cover_hash            TEXT REFERENCES covers(cover_hash) ON DELETE SET NULL,
    has_embedded_lyrics   INTEGER NOT NULL DEFAULT 0,
    play_count            INTEGER NOT NULL DEFAULT 0,
    last_seen_gen         INTEGER NOT NULL DEFAULT 0,
    added_at_ms           INTEGER NOT NULL DEFAULT 0
);

CREATE INDEX IF NOT EXISTS idx_tracks_fingerprint   ON tracks(content_fingerprint);
CREATE INDEX IF NOT EXISTS idx_tracks_title_sort    ON tracks(title_sort_key);
CREATE INDEX IF NOT EXISTS idx_tracks_album         ON tracks(album_sort_key, disc_number, track_number, title_sort_key);
CREATE INDEX IF NOT EXISTS idx_tracks_album_artist  ON tracks(album_artist_sort_key);
CREATE INDEX IF NOT EXISTS idx_tracks_genre         ON tracks(genre_sort_key);
CREATE INDEX IF NOT EXISTS idx_tracks_parent_dir    ON tracks(parent_dir);
CREATE INDEX IF NOT EXISTS idx_tracks_root_dir      ON tracks(root_dir);
CREATE INDEX IF NOT EXISTS idx_tracks_last_seen_gen ON tracks(last_seen_gen);
CREATE INDEX IF NOT EXISTS idx_tracks_hires         ON tracks(is_hires) WHERE is_hires = 1;
CREATE INDEX IF NOT EXISTS idx_tracks_dsd           ON tracks(is_dsd) WHERE is_dsd = 1;

CREATE TABLE IF NOT EXISTS artists (
    id         INTEGER PRIMARY KEY AUTOINCREMENT,
    name       TEXT NOT NULL UNIQUE,
    sort_key   TEXT NOT NULL,
    cover_hash TEXT REFERENCES covers(cover_hash) ON DELETE SET NULL
);

CREATE INDEX IF NOT EXISTS idx_artists_sort ON artists(sort_key);

CREATE TABLE IF NOT EXISTS track_artists (
    track_id  INTEGER NOT NULL REFERENCES tracks(id) ON DELETE CASCADE,
    artist_id INTEGER NOT NULL REFERENCES artists(id) ON DELETE CASCADE,
    role      TEXT NOT NULL DEFAULT 'artist',
    PRIMARY KEY (track_id, artist_id, role)
);

CREATE INDEX IF NOT EXISTS idx_track_artists_artist ON track_artists(artist_id, role);

CREATE TABLE IF NOT EXISTS favorites (
    content_fingerprint TEXT PRIMARY KEY,
    last_track_id       INTEGER REFERENCES tracks(id) ON DELETE SET NULL,
    fallback_path       TEXT NOT NULL DEFAULT '',
    created_at_ms       INTEGER NOT NULL DEFAULT 0
);

CREATE TABLE IF NOT EXISTS playlists (
    id          INTEGER PRIMARY KEY AUTOINCREMENT,
    name        TEXT NOT NULL,
    sort_key    TEXT NOT NULL,
    source_path TEXT UNIQUE,
    parent_dir  TEXT NOT NULL DEFAULT '',
    mtime_ms    INTEGER
);

CREATE INDEX IF NOT EXISTS idx_playlists_sort       ON playlists(sort_key);
CREATE INDEX IF NOT EXISTS idx_playlists_parent_dir ON playlists(parent_dir);

CREATE TABLE IF NOT EXISTS playlist_tracks (
    playlist_id INTEGER NOT NULL REFERENCES playlists(id) ON DELETE CASCADE,
    position    INTEGER NOT NULL,
    track_id    INTEGER NOT NULL REFERENCES tracks(id) ON DELETE CASCADE,
    PRIMARY KEY (playlist_id, position)
);

CREATE TABLE IF NOT EXISTS play_queue (
    position INTEGER PRIMARY KEY,
    track_id INTEGER NOT NULL REFERENCES tracks(id) ON DELETE CASCADE
);

CREATE TABLE IF NOT EXISTS eq_profiles (
    id         INTEGER PRIMARY KEY AUTOINCREMENT,
    name       TEXT NOT NULL UNIQUE,
    mode       INTEGER NOT NULL DEFAULT 0,
    preamp_db  REAL NOT NULL DEFAULT 0.0,
    bands_json TEXT NOT NULL DEFAULT '[]',
    is_builtin INTEGER NOT NULL DEFAULT 0
);

INSERT OR IGNORE INTO app_kv (key, value, updated_at)
VALUES ('sort_key_version', '1', 0);

INSERT OR IGNORE INTO app_kv (key, value, updated_at)
VALUES ('scan_generation', '0', 0);

PRAGMA user_version = 1;
"#;

/// Opens a file-backed SQLite database, enables WAL + foreign keys, and applies migrations.
pub fn open_database(path: &Path) -> Result<Connection, LibraryError> {
    if let Some(parent) = path.parent() {
        if !parent.as_os_str().is_empty() {
            std::fs::create_dir_all(parent)?;
        }
    }
    let mut conn = Connection::open(path)?;
    init_database(&mut conn)?;
    Ok(conn)
}

/// Configures WAL + foreign keys on an open connection and idempotently applies Schema v1.
pub fn init_database(conn: &mut Connection) -> Result<(), LibraryError> {
    conn.execute_batch(
        "PRAGMA journal_mode = WAL;
         PRAGMA synchronous = NORMAL;
         PRAGMA foreign_keys = ON;",
    )?;

    let current_version: i32 = conn.query_row("PRAGMA user_version;", [], |row| row.get(0))?;
    if current_version > SCHEMA_VERSION {
        return Err(LibraryError::UnsupportedSchemaVersion(current_version));
    }

    // Ensure full Schema v1 tables exist idempotently (handles fresh DBs and pre-G2 dev DBs).
    let tx = conn.transaction()?;
    tx.execute_batch(SCHEMA_V1_DDL)?;
    tx.commit()?;

    Ok(())
}
