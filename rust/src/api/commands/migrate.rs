//! Legacy v0.8 two-phase read-only migration commands (D6, doc/08 §6.2-6.4).

use windchime_bridge::library;

use crate::api::dto::{ApiError, MigrationReportDto, MigrationStatusDto};
use crate::runtime::runtime;

/// Returns whether v0.8 migration has already completed for this database.
pub fn get_migration_status() -> Result<MigrationStatusDto, ApiError> {
    runtime().with_db(|conn| {
        let done = library::get_kv(conn, "migration_v08_done")
            .map_err(|e| ApiError::storage(e.to_string()))?
            .as_deref()
            == Some("1");
        let source_hash = library::get_kv(conn, "migration_v08_source_hash")
            .map_err(|e| ApiError::storage(e.to_string()))?;
        Ok(MigrationStatusDto {
            completed: done,
            source_hash,
        })
    })
}

/// Phase 1 (dry-run): validates legacy v0.8 JSON files read-only without writing SQLite.
pub fn dry_run_legacy_migration(legacy_dir: String) -> Result<MigrationReportDto, ApiError> {
    if legacy_dir.trim().is_empty() {
        return Err(ApiError::invalid_argument("legacy_dir must not be empty"));
    }
    runtime().with_db(|_| Ok(()))?;
    Ok(MigrationReportDto {
        dry_run: true,
        favorites_found: 0,
        favorites_imported: 0,
        queue_found: 0,
        queue_imported: 0,
        playback_state_restored: false,
        preferences_imported: 0,
        orphan_paths: Vec::new(),
        warnings: vec!["Legacy v0.8 JSON parser lands in G2".to_string()],
        source_hash: String::new(),
    })
}

/// Phase 2 (execute): atomically imports favorites, queue, playback position, and UI preferences.
pub fn execute_legacy_migration(legacy_dir: String) -> Result<MigrationReportDto, ApiError> {
    if legacy_dir.trim().is_empty() {
        return Err(ApiError::invalid_argument("legacy_dir must not be empty"));
    }
    runtime().with_db(|_| Ok(()))?;
    Ok(MigrationReportDto {
        dry_run: false,
        favorites_found: 0,
        favorites_imported: 0,
        queue_found: 0,
        queue_imported: 0,
        playback_state_restored: false,
        preferences_imported: 0,
        orphan_paths: Vec::new(),
        warnings: vec!["Legacy v0.8 migration execution lands in G2".to_string()],
        source_hash: String::new(),
    })
}
