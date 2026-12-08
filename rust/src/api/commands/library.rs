//! Media library, multi-folder roots (D9), scanning, search (D7), and playlist commands.

use windchime_bridge::library;

use crate::api::dto::{
    ApiError, CoverPaletteDto, FolderListingDto, GroupKindDto, GroupPageDto, LibraryEvent,
    LibraryRootDto, LibraryRootKindDto, LibraryScopeDto, M3uImportReportDto, PageRequestDto,
    TrackDetailDto, TrackFilterDto, TrackPageDto,
};
use crate::runtime::{map_root_kind_to_domain, map_root_to_dto, now_unix_ms, runtime};

/// Lists all configured local music folders (D9).
pub fn list_library_roots() -> Result<Vec<LibraryRootDto>, ApiError> {
    runtime().with_db(|conn| {
        let roots =
            library::list_library_roots(conn).map_err(|e| ApiError::storage(e.to_string()))?;
        Ok(roots.into_iter().map(map_root_to_dto).collect())
    })
}

/// Adds or re-enables a local music root folder (D9).
pub fn add_library_root(
    path: String,
    display_name: String,
    kind: LibraryRootKindDto,
) -> Result<LibraryRootDto, ApiError> {
    let trimmed_path = path.trim();
    if trimmed_path.is_empty() {
        return Err(ApiError::invalid_argument("root path must not be empty"));
    }
    let resolved_name = if display_name.trim().is_empty() {
        trimmed_path.to_string()
    } else {
        display_name.trim().to_string()
    };

    let created = runtime().with_db(|conn| {
        let now = now_unix_ms();
        let domain_kind = map_root_kind_to_domain(kind);
        let id = library::upsert_library_root(conn, trimmed_path, &resolved_name, domain_kind, now)
            .map_err(|e| ApiError::storage(e.to_string()))?;
        let roots =
            library::list_library_roots(conn).map_err(|e| ApiError::storage(e.to_string()))?;
        roots
            .into_iter()
            .find(|r| r.id == id)
            .map(map_root_to_dto)
            .ok_or_else(|| ApiError::internal("inserted library root could not be read back"))
    })?;

    runtime().emit_library_updated(vec![LibraryScopeDto::Roots]);
    Ok(created)
}

/// Enables or disables a configured music folder without deleting it (D9).
pub fn set_library_root_enabled(root_id: i64, enabled: bool) -> Result<(), ApiError> {
    let updated = runtime().with_db(|conn| {
        library::set_library_root_enabled(conn, root_id, enabled)
            .map_err(|e| ApiError::storage(e.to_string()))
    })?;
    if !updated {
        return Err(ApiError::not_found(format!(
            "library root {root_id} does not exist"
        )));
    }
    runtime().emit_library_updated(vec![LibraryScopeDto::Roots]);
    Ok(())
}

/// Removes a configured music folder by ID (D9).
pub fn remove_library_root(root_id: i64) -> Result<(), ApiError> {
    let removed = runtime().with_db(|conn| {
        library::remove_library_root(conn, root_id).map_err(|e| ApiError::storage(e.to_string()))
    })?;
    if !removed {
        return Err(ApiError::not_found(format!(
            "library root {root_id} does not exist"
        )));
    }
    runtime().emit_library_updated(vec![LibraryScopeDto::Roots]);
    Ok(())
}

/// Starts a background incremental (`full_rescan = false`) or full (`full_rescan = true`) scan.
pub fn start_scan(full_rescan: bool) -> Result<u64, ApiError> {
    // Ensure engine/DB is initialized before dispatching scan job.
    runtime().with_db(|_| Ok(()))?;
    let job_id = runtime().next_scan_job_id();
    runtime().emit_library_event(LibraryEvent::ScanStarted {
        job_id,
        full_rescan,
    });
    // Parallel rayon scanner is implemented in G2; emit immediate 0-work completion for now.
    runtime().emit_library_event(LibraryEvent::ScanCompleted {
        job_id,
        added: 0,
        updated: 0,
        removed: 0,
        skipped: 0,
        duration_ms: 0,
    });
    Ok(job_id)
}

/// Cancels an active scan job by ID.
pub fn cancel_scan(job_id: u64) -> Result<(), ApiError> {
    runtime().emit_library_event(LibraryEvent::ScanCancelled { job_id });
    Ok(())
}

/// Queries tracks by filter and offset/limit pagination (replaces 10 legacy commands).
pub fn query_tracks(
    _filter: TrackFilterDto,
    page: PageRequestDto,
) -> Result<TrackPageDto, ApiError> {
    runtime().with_db(|_| Ok(()))?;
    Ok(TrackPageDto {
        items: Vec::new(),
        total_count: 0,
        offset: page.offset,
        has_more: false,
    })
}

/// Queries library groupings (Artist / Album / AlbumArtist / Genre / Playlist / Folder).
pub fn query_groups(_kind: GroupKindDto, page: PageRequestDto) -> Result<GroupPageDto, ApiError> {
    runtime().with_db(|_| Ok(()))?;
    Ok(GroupPageDto {
        items: Vec::new(),
        total_count: 0,
        offset: page.offset,
        has_more: false,
    })
}

/// Minimal v1 search across title, artist, and album (D7).
pub fn search_tracks(query: String, page: PageRequestDto) -> Result<TrackPageDto, ApiError> {
    runtime().with_db(|_| Ok(()))?;
    let _trimmed = query.trim();
    Ok(TrackPageDto {
        items: Vec::new(),
        total_count: 0,
        offset: page.offset,
        has_more: false,
    })
}

/// Retrieves full metadata for a single track by ID.
pub fn get_track_detail(track_id: i64) -> Result<TrackDetailDto, ApiError> {
    runtime().with_db(|_| Ok(()))?;
    Err(ApiError::not_found(format!(
        "track {track_id} not found (scanner lands in G2)"
    )))
}

/// Retrieves the precomputed cover palette (BT.601 luma + 3 dominant colors) by BLAKE3 hash.
pub fn get_cover_palette(cover_hash: String) -> Result<Option<CoverPaletteDto>, ApiError> {
    if cover_hash.trim().is_empty() {
        return Err(ApiError::invalid_argument("cover_hash must not be empty"));
    }
    runtime().with_db(|_| Ok(()))?;
    Ok(None)
}

/// Toggles favorite status for a track (bound to content fingerprint in G2).
pub fn toggle_favorite(track_id: i64) -> Result<bool, ApiError> {
    runtime().with_db(|_| Ok(()))?;
    Err(ApiError::not_found(format!(
        "track {track_id} not found (favorites table lands in G2)"
    )))
}

/// Imports an external `.m3u` / `.m3u8` playlist file.
pub fn import_m3u(file_path: String) -> Result<M3uImportReportDto, ApiError> {
    if file_path.trim().is_empty() {
        return Err(ApiError::invalid_argument("file_path must not be empty"));
    }
    runtime().with_db(|_| Ok(()))?;
    Err(ApiError::not_found(format!(
        "m3u import target '{file_path}' deferred to G2 scanner"
    )))
}

/// Lists subfolders, `.m3u` playlists, and direct tracks at `dir_path` (or root list when `None`).
pub fn list_folder_entries(dir_path: Option<String>) -> Result<FolderListingDto, ApiError> {
    runtime().with_db(|_| Ok(()))?;
    Ok(FolderListingDto {
        current_path: dir_path,
        folders: Vec::new(),
        playlists: Vec::new(),
        tracks: Vec::new(),
    })
}
