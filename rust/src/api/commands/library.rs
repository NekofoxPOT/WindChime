//! Media library, multi-folder roots (D9), scanning, search (D7), and playlist commands.

use windchime_bridge::library::{
    self, CoverRecord, FolderListing, GroupKind, GroupSummaryRow, TrackDetailRow, TrackFilter,
    TrackSummaryRow,
};
use windchime_bridge::metadata::{
    resolve_track_lyrics, AudioFormat, LyricsSourceKind, LyricsSourcePriority, QualityBadge,
};

use crate::api::dto::{
    ApiError, AudioFormatDto, CoverPaletteDto, FolderEntryDto, FolderListingDto, FolderPlaylistDto,
    GroupKindDto, GroupPageDto, GroupSummaryDto, LibraryRootDto, LibraryRootKindDto,
    LibraryScopeDto, LyricLineDto, LyricsSourceKindDto, LyricsSourcePriorityDto,
    M3uImportReportDto, PageRequestDto, QualityBadgeDto, TrackDetailDto, TrackFilterDto,
    TrackLyricsDto, TrackPageDto, TrackSummaryDto,
};
use crate::runtime::{map_root_kind_to_domain, map_root_to_dto, now_unix_ms, runtime};

/// Removes a single imported external track from the index (source file untouched).
pub fn remove_external_track(track_id: i64) -> Result<bool, ApiError> {
    let removed = runtime().with_db(|conn| {
        library::delete_external_track(conn, track_id).map_err(|e| ApiError::storage(e.to_string()))
    })?;
    if removed {
        runtime().prune_track_ids_from_queue(&[track_id]);
        runtime().emit_library_updated(vec![LibraryScopeDto::Tracks]);
    }
    Ok(removed)
}

/// Imports externally picked audio files by reference (HarmonyOS picker URIs) and
/// indexes them as `external` tracks without copying them into the app sandbox.
pub fn import_external_files(paths: Vec<String>) -> Result<u32, ApiError> {
    let imported = runtime().import_external_files(paths)?;
    runtime().emit_library_updated(vec![LibraryScopeDto::Tracks]);
    Ok(imported)
}

/// Lists all configured local music folders (D9).
pub fn list_library_roots() -> Result<Vec<LibraryRootDto>, ApiError> {
    runtime().with_db(|conn| {
        let roots =
            library::list_library_roots(conn).map_err(|e| ApiError::storage(e.to_string()))?;
        Ok(roots.into_iter().map(map_root_to_dto).collect())
    })
}

/// Adds or re-enables a local music root folder (D9) after strictly verifying that the path
/// exists on disk, is a directory, and is readable with current permissions.
pub fn add_library_root(
    path: String,
    display_name: String,
    kind: LibraryRootKindDto,
) -> Result<LibraryRootDto, ApiError> {
    let trimmed_path = path.trim();
    if trimmed_path.is_empty() {
        return Err(ApiError::invalid_argument("目录路径不能为空"));
    }

    let fs_path = std::path::Path::new(trimmed_path);
    let meta = std::fs::metadata(fs_path).map_err(|e| match e.kind() {
        std::io::ErrorKind::NotFound => {
            ApiError::new(crate::api::dto::ApiErrorCode::NotFound, "目录不存在")
        }
        std::io::ErrorKind::PermissionDenied => ApiError::new(
            crate::api::dto::ApiErrorCode::PermissionDenied,
            "没有权限访问该目录",
        ),
        _ => ApiError::invalid_argument(format!("目录路径无效: {e}")),
    })?;
    if !meta.is_dir() {
        return Err(ApiError::invalid_argument("该路径不是文件夹"));
    }
    std::fs::read_dir(fs_path).map_err(|e| match e.kind() {
        std::io::ErrorKind::PermissionDenied => ApiError::new(
            crate::api::dto::ApiErrorCode::PermissionDenied,
            "没有读取该目录的权限",
        ),
        _ => ApiError::invalid_argument(format!("无法读取目录内容: {e}")),
    })?;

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
    runtime().sync_queue_with_db();
    runtime().emit_library_updated(vec![
        LibraryScopeDto::Roots,
        LibraryScopeDto::Tracks,
        LibraryScopeDto::Playlists,
    ]);
    Ok(())
}

/// Starts a background incremental (`full_rescan = false`) or full (`full_rescan = true`) scan.
pub fn start_scan(full_rescan: bool) -> Result<u64, ApiError> {
    runtime().start_background_scan(full_rescan)
}

/// Cancels an active scan job by ID.
pub fn cancel_scan(job_id: u64) -> Result<(), ApiError> {
    runtime().cancel_background_scan(job_id)
}

/// Queries tracks by filter and offset/limit pagination (replaces 10 legacy commands).
pub fn query_tracks(
    filter: TrackFilterDto,
    page: PageRequestDto,
) -> Result<TrackPageDto, ApiError> {
    let domain_filter = map_filter(filter);
    runtime().with_db(|conn| {
        let res = library::query_tracks(conn, &domain_filter, page.offset, page.limit)
            .map_err(|e| ApiError::storage(e.to_string()))?;
        Ok(TrackPageDto {
            items: res.items.into_iter().map(map_track_summary).collect(),
            total_count: res.total_count,
            offset: res.offset,
            has_more: res.has_more,
        })
    })
}

/// Queries library groupings (Artist / Album / AlbumArtist / Genre / Playlist / Folder).
pub fn query_groups(kind: GroupKindDto, page: PageRequestDto) -> Result<GroupPageDto, ApiError> {
    let domain_kind = match kind {
        GroupKindDto::Artist => GroupKind::Artist,
        GroupKindDto::Album => GroupKind::Album,
        GroupKindDto::AlbumArtist => GroupKind::AlbumArtist,
        GroupKindDto::Genre => GroupKind::Genre,
        GroupKindDto::Playlist => GroupKind::Playlist,
        GroupKindDto::Folder => GroupKind::Folder,
    };
    runtime().with_db(|conn| {
        let res = library::query_groups(conn, domain_kind, page.offset, page.limit)
            .map_err(|e| ApiError::storage(e.to_string()))?;
        Ok(GroupPageDto {
            items: res.items.into_iter().map(map_group_summary).collect(),
            total_count: res.total_count,
            offset: res.offset,
            has_more: res.has_more,
        })
    })
}

/// Minimal v1 search across title, artist, and album (D7).
pub fn search_tracks(query: String, page: PageRequestDto) -> Result<TrackPageDto, ApiError> {
    runtime().with_db(|conn| {
        let res = library::search_tracks(conn, &query, page.offset, page.limit)
            .map_err(|e| ApiError::storage(e.to_string()))?;
        Ok(TrackPageDto {
            items: res.items.into_iter().map(map_track_summary).collect(),
            total_count: res.total_count,
            offset: res.offset,
            has_more: res.has_more,
        })
    })
}

/// Retrieves full metadata for a single track by ID.
pub fn get_track_detail(track_id: i64) -> Result<TrackDetailDto, ApiError> {
    runtime().with_db(|conn| {
        let row = library::get_track_detail(conn, track_id)
            .map_err(|e| ApiError::storage(e.to_string()))?
            .ok_or_else(|| ApiError::not_found(format!("track {track_id} not found")))?;
        Ok(map_track_detail(row))
    })
}

/// Resolves embedded or same-directory `.lrc` lyrics for `track_id` honoring `priority`.
pub fn get_track_lyrics(
    track_id: i64,
    priority: LyricsSourcePriorityDto,
) -> Result<TrackLyricsDto, ApiError> {
    let track_path = runtime().with_db(|conn| {
        let row = library::get_track_detail(conn, track_id)
            .map_err(|e| ApiError::storage(e.to_string()))?
            .ok_or_else(|| ApiError::not_found(format!("track {track_id} not found")))?;
        Ok(row.path)
    })?;

    let domain_priority = match priority {
        LyricsSourcePriorityDto::EmbeddedFirst => LyricsSourcePriority::EmbeddedFirst,
        LyricsSourcePriorityDto::LrcFirst => LyricsSourcePriority::LrcFirst,
    };
    let resolved = resolve_track_lyrics(std::path::Path::new(&track_path), domain_priority);

    let active_source = match resolved.active_source {
        LyricsSourceKind::None => LyricsSourceKindDto::None,
        LyricsSourceKind::Embedded => LyricsSourceKindDto::Embedded,
        LyricsSourceKind::LrcFile => LyricsSourceKindDto::LrcFile,
    };

    Ok(TrackLyricsDto {
        track_id,
        active_source,
        has_embedded: resolved.has_embedded,
        has_lrc_file: resolved.has_lrc_file,
        is_synced: resolved.is_synced,
        lines: resolved
            .lines
            .into_iter()
            .map(|line| LyricLineDto {
                time_ms: line.time_ms,
                text: line.text,
                translation: line.translation,
            })
            .collect(),
    })
}

/// Retrieves the precomputed cover palette (BT.601 luma + 3 dominant colors) by BLAKE3 hash.
pub fn get_cover_palette(cover_hash: String) -> Result<Option<CoverPaletteDto>, ApiError> {
    let trimmed = cover_hash.trim();
    if trimmed.is_empty() {
        return Err(ApiError::invalid_argument("cover_hash must not be empty"));
    }
    runtime().with_db(|conn| {
        let cover =
            library::get_cover(conn, trimmed).map_err(|e| ApiError::storage(e.to_string()))?;
        Ok(cover.map(map_cover_palette))
    })
}

/// Toggles favorite status for a track (bound to stable `content_fingerprint`).
pub fn toggle_favorite(track_id: i64) -> Result<bool, ApiError> {
    let new_state = runtime().with_db(|conn| {
        library::toggle_favorite(conn, track_id, now_unix_ms())
            .map_err(|e| ApiError::storage(e.to_string()))?
            .ok_or_else(|| ApiError::not_found(format!("track {track_id} not found")))
    })?;
    runtime().emit_library_updated(vec![LibraryScopeDto::Favorites, LibraryScopeDto::Tracks]);
    Ok(new_state)
}

/// Imports an external `.m3u` / `.m3u8` playlist file.
pub fn import_m3u(file_path: String) -> Result<M3uImportReportDto, ApiError> {
    let trimmed = file_path.trim();
    if trimmed.is_empty() {
        return Err(ApiError::invalid_argument("file_path must not be empty"));
    }
    let path = std::path::Path::new(trimmed);
    if !path.is_file() {
        return Err(ApiError::not_found(format!(
            "playlist file not found: {trimmed}"
        )));
    }
    let report = runtime().with_db(|conn| {
        library::import_m3u_file(conn, path).map_err(|e| ApiError::storage(e.to_string()))
    })?;
    runtime().emit_library_updated(vec![LibraryScopeDto::Playlists]);
    Ok(M3uImportReportDto {
        playlist_id: report.playlist_id,
        name: report.name,
        matched_tracks: report.matched_tracks,
        missing_entries: report.missing_entries,
    })
}

/// Lists subfolders, `.m3u` playlists, and direct tracks at `dir_path` (or root list when `None`).
pub fn list_folder_entries(dir_path: Option<String>) -> Result<FolderListingDto, ApiError> {
    runtime().with_db(|conn| {
        let listing = library::list_folder_entries(conn, dir_path.as_deref())
            .map_err(|e| ApiError::storage(e.to_string()))?;
        Ok(map_folder_listing(listing))
    })
}

pub(crate) fn map_filter(filter: TrackFilterDto) -> TrackFilter {
    match filter {
        TrackFilterDto::All => TrackFilter::All,
        TrackFilterDto::Favorites => TrackFilter::Favorites,
        TrackFilterDto::HiRes => TrackFilter::HiRes,
        TrackFilterDto::Dsd => TrackFilter::Dsd,
        TrackFilterDto::External => TrackFilter::External,
        TrackFilterDto::ByArtist { artist_id } => TrackFilter::ByArtist(artist_id),
        TrackFilterDto::ByAlbum { album_name } => TrackFilter::ByAlbum(album_name),
        TrackFilterDto::ByAlbumArtist { album_artist } => TrackFilter::ByAlbumArtist(album_artist),
        TrackFilterDto::ByGenre { genre } => TrackFilter::ByGenre(genre),
        TrackFilterDto::ByPlaylist { playlist_id } => TrackFilter::ByPlaylist(playlist_id),
        TrackFilterDto::ByFolder { dir_path } => TrackFilter::ByFolder(dir_path),
    }
}

fn map_format(fmt: AudioFormat) -> AudioFormatDto {
    match fmt {
        AudioFormat::Flac => AudioFormatDto::Flac,
        AudioFormat::Wav => AudioFormatDto::Wav,
        AudioFormat::Alac => AudioFormatDto::Alac,
        AudioFormat::Aiff => AudioFormatDto::Aiff,
        AudioFormat::Mp3 => AudioFormatDto::Mp3,
        AudioFormat::Aac => AudioFormatDto::Aac,
        AudioFormat::OggVorbis => AudioFormatDto::OggVorbis,
        AudioFormat::Dsf => AudioFormatDto::Dsf,
        AudioFormat::Dff => AudioFormatDto::Dff,
        AudioFormat::Unknown => AudioFormatDto::Unknown,
    }
}

fn map_badge(badge: QualityBadge) -> QualityBadgeDto {
    match badge {
        QualityBadge::Standard => QualityBadgeDto::Standard,
        QualityBadge::HiRes => QualityBadgeDto::HiRes,
        QualityBadge::Dsd => QualityBadgeDto::Dsd,
    }
}

fn map_track_summary(row: TrackSummaryRow) -> TrackSummaryDto {
    TrackSummaryDto {
        id: row.id,
        title: row.title,
        artist_display: row.artist_display,
        album_name: row.album_name,
        format: map_format(row.format),
        quality_badge: map_badge(row.quality_badge),
        sample_rate_hz: row.sample_rate_hz,
        bit_depth: row.bit_depth,
        bitrate_bps: row.bitrate_bps,
        duration_ms: row.duration_ms,
        is_favorite: row.is_favorite,
        thumb_cover_path: row.thumb_cover_path,
    }
}

fn map_track_detail(row: TrackDetailRow) -> TrackDetailDto {
    TrackDetailDto {
        id: row.id,
        path: row.path,
        file_name: row.file_name,
        file_size: row.file_size,
        content_fingerprint: row.content_fingerprint,
        title: row.title,
        artist_display: row.artist_display,
        artists: row.artists,
        album_name: row.album_name,
        album_artist: row.album_artist,
        genre: row.genre,
        format: map_format(row.format),
        codec: row.codec,
        quality_badge: map_badge(row.quality_badge),
        channels: row.channels,
        sample_rate_hz: row.sample_rate_hz,
        bit_depth: row.bit_depth,
        bitrate_bps: row.bitrate_bps,
        duration_ms: row.duration_ms,
        track_number: row.track_number,
        disc_number: row.disc_number,
        year: row.year,
        is_favorite: row.is_favorite,
        play_count: row.play_count,
        cover_hash: row.cover_hash,
        thumb_cover_path: row.thumb_cover_path,
        medium_cover_path: row.medium_cover_path,
    }
}

fn map_group_summary(row: GroupSummaryRow) -> GroupSummaryDto {
    GroupSummaryDto {
        id: row.id,
        title: row.title,
        subtitle: row.subtitle,
        track_count: row.track_count,
        thumb_cover_path: row.thumb_cover_path,
    }
}

fn map_cover_palette(cover: CoverRecord) -> CoverPaletteDto {
    CoverPaletteDto {
        cover_hash: cover.cover_hash,
        thumb_path: cover.thumb_path,
        medium_path: cover.medium_path,
        avg_luma: cover.avg_light,
        is_light: cover.is_light,
        primary_color_argb: cover.primary_color_argb,
        dominant_colors_argb: cover.dominant_colors_argb.to_vec(),
    }
}

fn map_folder_listing(listing: FolderListing) -> FolderListingDto {
    FolderListingDto {
        current_path: listing.current_path,
        folders: listing
            .folders
            .into_iter()
            .map(|f| FolderEntryDto {
                path: f.path,
                name: f.name,
                track_count: f.track_count,
            })
            .collect(),
        playlists: listing
            .playlists
            .into_iter()
            .map(|p| FolderPlaylistDto {
                playlist_id: p.playlist_id,
                name: p.name,
                source_path: p.source_path,
                track_count: p.track_count,
            })
            .collect(),
        tracks: listing.tracks.into_iter().map(map_track_summary).collect(),
    }
}
