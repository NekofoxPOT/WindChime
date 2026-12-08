//! SQLite (WAL) media library storage, multi-folder root registry (D9),
//! incremental scan generations, and schema migration runner for WindChime (铃音).

use std::path::Path;

use rusqlite::{params, Connection};
pub use windchime_metadata::{AudioFormat, ContentFingerprint, QualityBadge, TrackMetadata};
pub use windchime_visual::{CoverPalette, CoverTier};

/// Current SQLite `PRAGMA user_version` managed by [`init_database`].
pub const SCHEMA_VERSION: i32 = 1;

/// Monotonic sort-key algorithm version persisted in `app_kv` (doc/08 §6.1).
pub const SORT_KEY_VERSION: i64 = 1;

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

/// Configures WAL + foreign keys on an open connection and idempotently runs migrations.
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

    if current_version < 1 {
        let tx = conn.transaction()?;
        tx.execute_batch(
            "CREATE TABLE IF NOT EXISTS app_kv (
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

             INSERT OR IGNORE INTO app_kv (key, value, updated_at)
             VALUES ('sort_key_version', '1', 0);

             INSERT OR IGNORE INTO app_kv (key, value, updated_at)
             VALUES ('scan_generation', '0', 0);

             PRAGMA user_version = 1;",
        )?;
        tx.commit()?;
    }

    Ok(())
}

/// Registers (or updates display metadata for) a local music root folder (D9).
pub fn upsert_library_root(
    conn: &Connection,
    path: &str,
    display_name: &str,
    kind: LibraryRootKind,
    added_at_ms: i64,
) -> Result<i64, LibraryError> {
    conn.execute(
        "INSERT INTO library_roots (path, display_name, kind, enabled, added_at_ms)
         VALUES (?1, ?2, ?3, 1, ?4)
         ON CONFLICT(path) DO UPDATE SET
             display_name = excluded.display_name,
             kind = excluded.kind,
             enabled = 1",
        params![path, display_name, kind.as_str(), added_at_ms],
    )?;
    let id: i64 = conn.query_row(
        "SELECT id FROM library_roots WHERE path = ?1",
        params![path],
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

/// Enables or disables a configured local music root folder by ID (D9).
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

/// Removes a configured local music root folder by ID (D9).
pub fn remove_library_root(conn: &Connection, root_id: i64) -> Result<bool, LibraryError> {
    let changed = conn.execute("DELETE FROM library_roots WHERE id = ?1", params![root_id])?;
    Ok(changed > 0)
}

/// Reads a single key from `app_kv`.
pub fn get_kv(conn: &Connection, key: &str) -> Result<Option<String>, LibraryError> {
    let mut stmt = conn.prepare("SELECT value FROM app_kv WHERE key = ?1")?;
    let mut rows = stmt.query(params![key])?;
    if let Some(row) = rows.next()? {
        Ok(Some(row.get(0)?))
    } else {
        Ok(None)
    }
}

/// Writes (upserts) a single key-value entry into `app_kv`.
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

/// Lists all key-value entries in `app_kv` ordered by key.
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

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn schema_bootstrap_is_idempotent_and_manages_multiple_roots() {
        let mut conn = Connection::open_in_memory().expect("in-memory sqlite should open");
        init_database(&mut conn).expect("first init should succeed");
        init_database(&mut conn).expect("second init should be idempotent");

        let version: i32 = conn
            .query_row("PRAGMA user_version;", [], |row| row.get(0))
            .expect("user_version query");
        assert_eq!(version, SCHEMA_VERSION);

        let sort_ver: String = conn
            .query_row(
                "SELECT value FROM app_kv WHERE key = 'sort_key_version'",
                [],
                |row| row.get(0),
            )
            .expect("sort_key_version should be seeded");
        assert_eq!(sort_ver, SORT_KEY_VERSION.to_string());

        let id1 = upsert_library_root(
            &conn,
            "/storage/emulated/0/Music/Lossless",
            "Lossless",
            LibraryRootKind::UserFolder,
            1_000,
        )
        .expect("insert first root");
        let id2 = upsert_library_root(
            &conn,
            "/storage/emulated/0/Download/铃音",
            "铃音旧目录",
            LibraryRootKind::LegacyDownloadDir,
            2_000,
        )
        .expect("insert second root");
        assert_ne!(id1, id2);

        let roots = list_library_roots(&conn).expect("list roots");
        assert_eq!(roots.len(), 2);
        assert_eq!(roots[0].kind, LibraryRootKind::UserFolder);
        assert_eq!(roots[1].kind, LibraryRootKind::LegacyDownloadDir);
    }
}
