use std::path::Path;
use std::sync::atomic::{AtomicU64, Ordering};
use std::thread;
use std::time::{Duration, Instant};

use rusqlite::{params, Connection};

use crate::frb_generated::StreamSink;

static HEARTBEAT_GEN: AtomicU64 = AtomicU64::new(0);

#[derive(Debug, Clone)]
pub struct SqliteProbeRow {
    pub id: i64,
    pub title: String,
    pub sample_rate: i32,
    pub format: String,
}

#[derive(Debug, Clone)]
pub struct SqliteProbeReport {
    pub sqlite_version: String,
    pub journal_mode: String,
    pub db_path: String,
    pub rows: Vec<SqliteProbeRow>,
}

#[derive(Debug, Clone)]
pub struct HeartbeatTick {
    pub seq: u64,
    pub elapsed_ms: u64,
}

/// G0 Spike 1: 验证 bundled SQLite (WAL 模式) 在 Android / Windows 上读写 10 行记录。
pub fn run_sqlite_probe(db_path: String) -> Result<SqliteProbeReport, String> {
    let path = Path::new(&db_path);
    if let Some(parent) = path.parent() {
        if !parent.as_os_str().is_empty() {
            std::fs::create_dir_all(parent)
                .map_err(|e| format!("failed to create db parent dir: {e}"))?;
        }
    }

    let mut conn = Connection::open(path).map_err(|e| format!("failed to open sqlite db: {e}"))?;

    let journal_mode: String = conn
        .query_row("PRAGMA journal_mode = WAL;", [], |row| row.get(0))
        .map_err(|e| format!("failed to set WAL mode: {e}"))?;

    conn.execute_batch(
        "PRAGMA foreign_keys = ON;
         DROP TABLE IF EXISTS g0_probe_tracks;
         CREATE TABLE g0_probe_tracks (
             id          INTEGER PRIMARY KEY AUTOINCREMENT,
             title       TEXT NOT NULL,
             sample_rate INTEGER NOT NULL,
             format      TEXT NOT NULL
         );",
    )
    .map_err(|e| format!("failed to initialize probe schema: {e}"))?;

    let samples: [(&str, i32, &str); 10] = [
        ("WindChime Prelude", 44_100, "flac"),
        ("Sakura Breeze", 48_000, "flac"),
        ("Liquid Glass Nocturne", 88_200, "flac"),
        ("NekoFox Resonance", 96_000, "flac"),
        ("Midnight Hi-Res", 176_400, "wav"),
        ("Crystal Studio Master", 192_000, "flac"),
        ("SACD Dreamscape", 2_822_400, "dsf"),
        ("DSD128 Horizon", 5_644_800, "dff"),
        ("Acoustic Vinyl Echo", 44_100, "alac"),
        ("Morning Chime", 48_000, "mp3"),
    ];

    {
        let tx = conn
            .transaction()
            .map_err(|e| format!("failed to begin transaction: {e}"))?;
        for (title, sample_rate, format) in samples {
            tx.execute(
                "INSERT INTO g0_probe_tracks (title, sample_rate, format) VALUES (?1, ?2, ?3)",
                params![title, sample_rate, format],
            )
            .map_err(|e| format!("failed to insert sample row: {e}"))?;
        }
        tx.commit()
            .map_err(|e| format!("failed to commit probe rows: {e}"))?;
    }

    let sqlite_version: String = conn
        .query_row("SELECT sqlite_version();", [], |row| row.get(0))
        .map_err(|e| format!("failed to query sqlite_version: {e}"))?;

    let mut stmt = conn
        .prepare("SELECT id, title, sample_rate, format FROM g0_probe_tracks ORDER BY id ASC")
        .map_err(|e| format!("failed to prepare select: {e}"))?;

    let rows_iter = stmt
        .query_map([], |row| {
            Ok(SqliteProbeRow {
                id: row.get(0)?,
                title: row.get(1)?,
                sample_rate: row.get(2)?,
                format: row.get(3)?,
            })
        })
        .map_err(|e| format!("failed to query rows: {e}"))?;

    let mut rows = Vec::with_capacity(10);
    for row in rows_iter {
        rows.push(row.map_err(|e| format!("failed to decode row: {e}"))?);
    }

    Ok(SqliteProbeReport {
        sqlite_version,
        journal_mode,
        db_path,
        rows,
    })
}

/// G0 Spike 2: 启动 10Hz StreamSink 心跳流，供真机长时间观测 Rust+Dart RSS 增长。
pub fn start_heartbeat_stream(
    sink: StreamSink<HeartbeatTick>,
    interval_ms: u64,
) -> Result<(), String> {
    let gen_id = HEARTBEAT_GEN.fetch_add(1, Ordering::SeqCst) + 1;
    let clamped_ms = interval_ms.clamp(10, 5_000);

    thread::Builder::new()
        .name(format!("g0-heartbeat-{gen_id}"))
        .spawn(move || {
            let start = Instant::now();
            let mut seq: u64 = 0;
            while HEARTBEAT_GEN.load(Ordering::Acquire) == gen_id {
                seq += 1;
                let tick = HeartbeatTick {
                    seq,
                    elapsed_ms: start.elapsed().as_millis() as u64,
                };
                if sink.add(tick).is_err() {
                    break;
                }
                thread::sleep(Duration::from_millis(clamped_ms));
            }
        })
        .map_err(|e| format!("failed to spawn heartbeat thread: {e}"))?;

    Ok(())
}

/// 停止当前运行中的 G0 心跳流线程。
#[flutter_rust_bridge::frb(sync)]
pub fn stop_heartbeat_stream() {
    HEARTBEAT_GEN.fetch_add(1, Ordering::SeqCst);
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn sqlite_probe_writes_and_reads_ten_rows_in_wal_mode() {
        let mut path = std::env::temp_dir();
        let unique = format!(
            "windchime_g0_probe_{}_{}.db",
            std::process::id(),
            std::time::SystemTime::now()
                .duration_since(std::time::UNIX_EPOCH)
                .map(|d| d.as_nanos())
                .unwrap_or(0)
        );
        path.push(unique);
        let path_str = path.to_string_lossy().into_owned();

        let report = run_sqlite_probe(path_str).expect("sqlite probe should succeed");
        assert_eq!(report.journal_mode.to_lowercase(), "wal");
        assert_eq!(report.rows.len(), 10);
        assert_eq!(report.rows[0].title, "WindChime Prelude");
        assert_eq!(report.rows[6].format, "dsf");
        assert_eq!(report.rows[6].sample_rate, 2_822_400);

        let _ = std::fs::remove_file(&path);
        let _ = std::fs::remove_file(format!("{}-wal", path.display()));
        let _ = std::fs::remove_file(format!("{}-shm", path.display()));
    }
}
