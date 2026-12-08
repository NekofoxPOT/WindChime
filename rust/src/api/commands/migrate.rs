//! Legacy v0.8 two-phase read-only migration commands (D6, doc/08 §6.2-6.4).

use std::path::Path;

use windchime_bridge::core::{
    dry_run_v08_migration, execute_v08_migration, LegacyMigrationReport, KV_MIGRATION_DONE,
    KV_MIGRATION_HASH,
};
use windchime_bridge::library;

use crate::api::dto::{
    ApiError, ApiErrorCode, LibraryScopeDto, MigrationReportDto, MigrationStatusDto, ToastCodeDto,
};
use crate::runtime::{now_unix_ms, runtime};

/// Returns whether v0.8 migration has already completed for this database.
pub fn get_migration_status() -> Result<MigrationStatusDto, ApiError> {
    runtime().with_db(|conn| {
        let done = library::get_kv(conn, KV_MIGRATION_DONE)
            .map_err(|e| ApiError::storage(e.to_string()))?
            .as_deref()
            == Some("1");
        let source_hash = library::get_kv(conn, KV_MIGRATION_HASH)
            .map_err(|e| ApiError::storage(e.to_string()))?;
        Ok(MigrationStatusDto {
            completed: done,
            source_hash,
        })
    })
}

/// Phase 1 (dry-run): validates legacy v0.8 JSON files read-only without writing SQLite.
pub fn dry_run_legacy_migration(legacy_dir: String) -> Result<MigrationReportDto, ApiError> {
    let trimmed = legacy_dir.trim();
    if trimmed.is_empty() {
        return Err(ApiError::invalid_argument("legacy_dir must not be empty"));
    }
    let report = runtime().with_db(|conn| {
        dry_run_v08_migration(conn, Path::new(trimmed))
            .map_err(|e| ApiError::new(ApiErrorCode::Migration, e.to_string()))
    })?;
    Ok(map_report(report))
}

/// Phase 2 (execute): atomically imports favorites, queue, playback position, and UI preferences.
pub fn execute_legacy_migration(legacy_dir: String) -> Result<MigrationReportDto, ApiError> {
    let trimmed = legacy_dir.trim();
    if trimmed.is_empty() {
        return Err(ApiError::invalid_argument("legacy_dir must not be empty"));
    }
    let (db_path, _) = runtime().db_paths()?;
    let report_path = db_path
        .parent()
        .map(|p| p.join("migration_v08_report.json"));

    let report = runtime().with_db_mut(|conn| {
        execute_v08_migration(
            conn,
            Path::new(trimmed),
            report_path.as_deref(),
            now_unix_ms(),
        )
        .map_err(|e| ApiError::new(ApiErrorCode::Migration, e.to_string()))
    })?;

    if !report.already_completed {
        runtime().emit_library_updated(vec![LibraryScopeDto::Favorites, LibraryScopeDto::Settings]);
        runtime().emit_toast(ToastCodeDto::MigrationCompleted, None);
    }

    Ok(map_report(report))
}

fn map_report(report: LegacyMigrationReport) -> MigrationReportDto {
    MigrationReportDto {
        dry_run: report.dry_run,
        favorites_found: report.favorites_found,
        favorites_imported: report.favorites_imported,
        queue_found: report.queue_found,
        queue_imported: report.queue_imported,
        playback_state_restored: report.playback_state_restored,
        preferences_imported: report.preferences_imported,
        orphan_paths: report.orphan_paths,
        warnings: report.warnings,
        source_hash: report.source_hash,
    }
}
