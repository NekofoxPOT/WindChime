//! Strongly-typed FFI Data Transfer Objects (DTOs), event payloads, and error codes
//! for WindChime (铃音).

use std::fmt;

/// Structured FFI error codes returned across the bridge.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum ApiErrorCode {
    InvalidArgument,
    NotInitialized,
    NotFound,
    UnsupportedFormat,
    AudioBackend,
    Storage,
    PermissionDenied,
    Cancelled,
    Internal,
}

/// Strongly-typed FFI error payload (replaces raw error strings).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ApiError {
    pub code: ApiErrorCode,
    pub message: String,
}

impl ApiError {
    pub fn new(code: ApiErrorCode, message: impl Into<String>) -> Self {
        Self {
            code,
            message: message.into(),
        }
    }

    pub fn invalid_argument(message: impl Into<String>) -> Self {
        Self::new(ApiErrorCode::InvalidArgument, message)
    }

    pub fn not_initialized() -> Self {
        Self::new(
            ApiErrorCode::NotInitialized,
            "WindChime engine has not been initialized; call init_engine first",
        )
    }

    pub fn not_found(message: impl Into<String>) -> Self {
        Self::new(ApiErrorCode::NotFound, message)
    }

    pub fn storage(message: impl Into<String>) -> Self {
        Self::new(ApiErrorCode::Storage, message)
    }

    pub fn internal(message: impl Into<String>) -> Self {
        Self::new(ApiErrorCode::Internal, message)
    }
}

impl fmt::Display for ApiError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(f, "[{:?}] {}", self.code, self.message)
    }
}

impl std::error::Error for ApiError {}

/// Playback order mode.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum PlayModeDto {
    Sequential,
    ListLoop,
    SingleLoop,
    Shuffle,
}

/// High-level playback status.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum PlaybackStatusDto {
    Stopped,
    Buffering,
    Playing,
    Paused,
    Ended,
}

/// Audio output backend kind reported for diagnostics / advanced fallback (D3 / D11).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum AudioBackendKindDto {
    AAudio,
    OpenSlEs,
    AudioTrack,
    CpalDesktop,
    Null,
}

/// User preference for advanced audio output fallback (D3 / D11).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum AudioBackendPreferenceDto {
    Auto,
    AAudio,
    OpenSlEs,
    AudioTrack,
}

/// Numeric audio quality tier badge.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum QualityBadgeDto {
    Standard,
    HiRes,
    Dsd,
}

/// User-selected priority between embedded audio tags and same-directory `.lrc` sidecar files.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum LyricsSourcePriorityDto {
    EmbeddedFirst,
    LrcFirst,
}

/// Effective resolved lyric source for a track.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum LyricsSourceKindDto {
    None,
    Embedded,
    LrcFile,
}

/// Single parsed lyric row (synced with millisecond timestamp or plain unsynced text).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct LyricLineDto {
    pub time_ms: Option<u64>,
    pub text: String,
    pub translation: Option<String>,
}

/// Resolved lyrics payload for a single track returned by `get_track_lyrics`.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct TrackLyricsDto {
    pub track_id: i64,
    pub active_source: LyricsSourceKindDto,
    pub has_embedded: bool,
    pub has_lrc_file: bool,
    pub is_synced: bool,
    pub lines: Vec<LyricLineDto>,
}

/// Audio container / codec format.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum AudioFormatDto {
    Flac,
    Wav,
    Alac,
    Aiff,
    Mp3,
    Aac,
    OggVorbis,
    Dsf,
    Dff,
    Unknown,
}

/// Configured local music folder kind (D9 multi-folder support).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum LibraryRootKindDto {
    UserFolder,
    LegacyDownloadDir,
    ImportedSandbox,
}

/// Structured toast event code mapped to WindChime kaomoji copy on the Flutter side.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum ToastCodeDto {
    CircuitBreakerTripped,
    TrackLoadFailedSkipping,
    WrappedToStart,
    WrappedToEnd,
    ListPlaybackFinished,
    SleepTimerPaused,
    SleepTimerStopAfterCurrent,
    UnsupportedFormatDst,
    ScanCompleted,
}

/// Scope hint emitted when library contents change so Flutter refreshes selectively.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum LibraryScopeDto {
    Roots,
    Tracks,
    Favorites,
    Playlists,
    Settings,
}

/// Library grouping dimension (10 dimensions including HR & DSD).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum GroupKindDto {
    Artist,
    Album,
    AlbumArtist,
    Genre,
    Playlist,
    Folder,
}

/// Filter applied to `query_tracks`.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum TrackFilterDto {
    All,
    Favorites,
    HiRes,
    Dsd,
    External,
    ByArtist { artist_id: i64 },
    ByAlbum { album_name: String },
    ByAlbumArtist { album_artist: String },
    ByGenre { genre: String },
    ByPlaylist { playlist_id: i64 },
    ByFolder { dir_path: String },
}

/// Offset/limit pagination request.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct PageRequestDto {
    pub offset: u32,
    pub limit: u32,
}

/// Configured music root folder record (D9).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct LibraryRootDto {
    pub id: i64,
    pub path: String,
    pub display_name: String,
    pub kind: LibraryRootKindDto,
    pub enabled: bool,
    pub added_at_ms: i64,
}

/// Configured music root folder with aggregated detail stats for Folder Manager (W38).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct LibraryRootStatsDto {
    pub id: i64,
    pub path: String,
    pub display_name: String,
    pub kind: LibraryRootKindDto,
    pub enabled: bool,
    pub added_at_ms: i64,
    pub track_count: u32,
    pub external_playlist_count: u32,
    pub total_size_bytes: u64,
}

/// Summary report returned after exporting or importing a `.nwce` backup file (D19 / W38).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct NwceBackupReportDto {
    pub settings_count: u32,
    pub favorites_count: u32,
    pub playlists_count: u32,
    pub matched_playlist_tracks: u32,
    pub has_avatar: bool,
    pub restored_avatar_path: Option<String>,
}

/// Extracted ambient visual palette for an album cover (zero Base64 across FFI).
#[derive(Debug, Clone, PartialEq)]
pub struct CoverPaletteDto {
    pub cover_hash: String,
    pub thumb_path: String,
    pub medium_path: String,
    pub avg_luma: u8,
    pub is_light: bool,
    pub is_high_contrast: bool,
    pub luma_std: f32,
    pub top_luma: u8,
    pub bottom_luma: u8,
    pub primary_color_argb: u32,
    pub dominant_colors_argb: Vec<u32>,
}

/// Compact track row DTO for virtualized lists (`SliverFixedExtentList`).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct TrackSummaryDto {
    pub id: i64,
    pub title: String,
    pub artist_display: String,
    pub album_name: String,
    pub format: AudioFormatDto,
    pub quality_badge: QualityBadgeDto,
    pub sample_rate_hz: u32,
    pub bit_depth: u16,
    pub bitrate_bps: u32,
    pub duration_ms: u64,
    pub is_favorite: bool,
    pub thumb_cover_path: Option<String>,
}

/// Full track detail DTO for the Now Playing page and track info glass sheet.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct TrackDetailDto {
    pub id: i64,
    pub path: String,
    pub file_name: String,
    pub file_size: u64,
    pub content_fingerprint: String,
    pub title: String,
    pub artist_display: String,
    pub artists: Vec<String>,
    pub album_name: String,
    pub album_artist: String,
    pub genre: String,
    pub format: AudioFormatDto,
    pub codec: String,
    pub quality_badge: QualityBadgeDto,
    pub channels: u16,
    pub sample_rate_hz: u32,
    pub bit_depth: u16,
    pub bitrate_bps: u32,
    pub duration_ms: u64,
    pub track_number: Option<u32>,
    pub disc_number: Option<u32>,
    pub year: Option<i32>,
    pub is_favorite: bool,
    pub play_count: u64,
    pub cover_hash: Option<String>,
    pub thumb_cover_path: Option<String>,
    pub medium_cover_path: Option<String>,
}

/// Paginated track list response.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct TrackPageDto {
    pub items: Vec<TrackSummaryDto>,
    pub total_count: u32,
    pub offset: u32,
    pub has_more: bool,
}

/// Generic group item DTO (artist / album / genre / playlist).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct GroupSummaryDto {
    pub id: String,
    pub title: String,
    pub subtitle: Option<String>,
    pub track_count: u32,
    pub thumb_cover_path: Option<String>,
}

/// Compact match row returned inside grouped Page-0 search results (W35 #5).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct SearchGroupMatchDto {
    pub id: String,
    pub title: String,
    pub subtitle: Option<String>,
    pub track_count: u32,
    pub thumb_cover_path: Option<String>,
    pub first_track_id: Option<i64>,
    pub matched_tracks: Vec<TrackSummaryDto>,
}

/// Categorized live search result powering Library Page-0 ("负一屏") (W35 #5).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct GroupedSearchResultDto {
    pub query: String,
    pub tracks: Vec<TrackSummaryDto>,
    pub playlists: Vec<SearchGroupMatchDto>,
    pub albums: Vec<SearchGroupMatchDto>,
    pub artists: Vec<SearchGroupMatchDto>,
    pub album_artists: Vec<SearchGroupMatchDto>,
    pub genres: Vec<SearchGroupMatchDto>,
    pub folders: Vec<SearchGroupMatchDto>,
}

/// Paginated group list response.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct GroupPageDto {
    pub items: Vec<GroupSummaryDto>,
    pub total_count: u32,
    pub offset: u32,
    pub has_more: bool,
}

/// Queue entry payload rendered in Page 0.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct QueueItemDto {
    pub track_id: i64,
    pub title: String,
    pub artist_display: String,
    pub duration_ms: u64,
    pub quality_badge: QualityBadgeDto,
    pub sample_rate_hz: u32,
    pub bit_depth: u16,
    pub bitrate_bps: u32,
    pub thumb_cover_path: Option<String>,
}

/// Paginated slice of the active playback queue (enables 1k / 10k / 1M track playlists with zero truncation).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct QueuePageDto {
    pub items: Vec<QueueItemDto>,
    pub total_count: u32,
    pub offset: u32,
    pub current_index: Option<u32>,
    pub generation_id: u64,
}

/// Folder browser entry for Page 2 directory view.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct FolderEntryDto {
    pub path: String,
    pub name: String,
    pub track_count: u32,
}

/// Folder browser playlist entry inside a directory.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct FolderPlaylistDto {
    pub playlist_id: i64,
    pub name: String,
    pub source_path: String,
    pub track_count: u32,
}

/// Folder browser response containing subfolders, `.m3u` playlists, and direct tracks.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct FolderListingDto {
    pub current_path: Option<String>,
    pub folders: Vec<FolderEntryDto>,
    pub playlists: Vec<FolderPlaylistDto>,
    pub tracks: Vec<TrackSummaryDto>,
}

/// Key-value setting entry stored in SQLite `app_kv`.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct SettingEntryDto {
    pub key: String,
    pub value: String,
}

/// Engine initialization report.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct EngineInitReportDto {
    pub db_path: String,
    pub cover_cache_dir: String,
    pub schema_version: i32,
    pub root_count: u32,
    pub was_warm_reattach: bool,
}

/// Compile-time workspace diagnostics snapshot.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct WorkspaceDiagnosticsDto {
    pub schema_version: i32,
    pub sort_key_version: i64,
    pub eq_band_count: u32,
    pub circuit_breaker_threshold: u8,
    pub default_accent_argb: u32,
    pub default_android_backend: AudioBackendKindDto,
    pub dsd_sample_badge: QualityBadgeDto,
}

/// Buffer prefill preset exposed in Audio Advanced Settings (W37 / W40 #10).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum AudioBufferPresetDto {
    LowLatency,
    Balanced,
    Stable,
    Custom,
}

/// SRC target sample-rate mode exposed in Audio Advanced Settings (W40 #10).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum AudioSrcModeDto {
    Disabled,
    Fixed44k1,
    Fixed48k,
    Fixed96k,
    Fixed192k,
}

/// Persisted advanced audio DSP & playback transition options (W37 / W40 #1 & #10).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct AudioAdvancedOptionsDto {
    pub gapless_enabled: bool,
    pub fade_enabled: bool,
    pub fade_duration_ms: u32,
    pub buffer_preset: AudioBufferPresetDto,
    pub custom_buffer_ms: u32,
    pub src_mode: AudioSrcModeDto,
    pub shuffle_keep_current_first: bool,
}

/// Runtime audio output diagnostics (D8 / D18 honest pipeline reporting).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct AudioDiagnosticsDto {
    pub active_backend: AudioBackendKindDto,
    pub preferred_backend: AudioBackendPreferenceDto,
    pub source_sample_rate_hz: Option<u32>,
    pub actual_output_sample_rate_hz: Option<u32>,
    pub resampling_active: bool,
    pub gapless_enabled: bool,
    pub fade_enabled: bool,
    pub fade_duration_ms: u32,
    pub buffer_preset: AudioBufferPresetDto,
    pub custom_buffer_ms: u32,
    pub src_mode: AudioSrcModeDto,
    pub shuffle_keep_current_first: bool,
    pub xrun_count: u64,
}

/// Result of importing a `.m3u` / `.m3u8` playlist file.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct M3uImportReportDto {
    pub playlist_id: i64,
    pub name: String,
    pub matched_tracks: u32,
    pub missing_entries: Vec<String>,
}

/// Origin category isolating user-managed internal playlists from scanned external `.m3u` files (D16).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum PlaylistKindDto {
    Internal,
    External,
}

/// Summary DTO representing an internal or external playlist.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct PlaylistSummaryDto {
    pub id: i64,
    pub name: String,
    pub kind: PlaylistKindDto,
    pub source_label: Option<String>,
    pub source_path: Option<String>,
    pub track_count: u32,
    pub updated_at_ms: i64,
    pub cover_paths: Vec<String>,
}

/// Result of deleting a track's source audio file (and optional sidecar `.lrc`).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct DeleteTrackReportDto {
    pub track_id: i64,
    pub deleted_audio_path: String,
    pub deleted_lrc_path: Option<String>,
}

// ============================================================================
// 7 Reactive Event Streams (Rust -> Flutter)
// ============================================================================

/// Stream 1: Discrete playback state transitions.
#[derive(Debug, Clone, PartialEq)]
pub struct PlaybackStateEvent {
    pub status: PlaybackStatusDto,
    pub play_mode: PlayModeDto,
    pub is_favorite: bool,
    pub volume: f32,
    pub generation_id: u64,
}

/// Lightweight adjacent track preview used by the Mini-Bar horizontal swipe carousel.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct MiniTrackPreviewDto {
    pub track_id: i64,
    pub file_name: String,
    pub title: String,
    pub thumb_cover_path: Option<String>,
}

/// Stream 2: Active track & ambient cover palette (guarded by monotonic `generation_id`).
#[derive(Debug, Clone, PartialEq)]
pub struct NowPlayingEvent {
    pub generation_id: u64,
    pub queue_index: Option<u32>,
    pub track: Option<TrackDetailDto>,
    pub cover_palette: Option<CoverPaletteDto>,
    pub prev_track: Option<MiniTrackPreviewDto>,
    pub next_track: Option<MiniTrackPreviewDto>,
}

/// Stream 3: Playback position (200ms while playing; immediate frame on seek).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct PositionEvent {
    pub generation_id: u64,
    pub position_ms: u64,
    pub duration_ms: u64,
}

/// Stream 4: Queue snapshots and granular delta mutations.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum QueueEvent {
    Snapshot {
        /// Full item list when queue size <= inline threshold; empty when virtualized via `query_queue_page`.
        items: Vec<QueueItemDto>,
        /// True total queue length (never truncated; supports 1k / 10k / 1M+ tracks).
        total_count: u32,
        current_index: Option<u32>,
        generation_id: u64,
    },
    Reordered {
        from_index: u32,
        to_index: u32,
        current_index: Option<u32>,
        generation_id: u64,
    },
    Removed {
        index: u32,
        current_index: Option<u32>,
        generation_id: u64,
    },
    Cleared {
        generation_id: u64,
    },
}

/// Stream 5: Sleep timer countdown (1Hz only while active).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct SleepTimerEvent {
    pub active: bool,
    pub remaining_sec: u32,
    pub stop_after_current: bool,
}

/// Stream 6: Library scan progress and selective invalidation events.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum LibraryEvent {
    ScanStarted {
        job_id: u64,
        full_rescan: bool,
    },
    ScanProgress {
        job_id: u64,
        scanned: u32,
        total: u32,
        current_file: String,
    },
    ScanCompleted {
        job_id: u64,
        added: u32,
        updated: u32,
        removed: u32,
        skipped: u32,
        duration_ms: u64,
    },
    ScanCancelled {
        job_id: u64,
    },
    LibraryUpdated {
        changed_scopes: Vec<LibraryScopeDto>,
    },
}

/// Stream 7: Structured toast event codes for Flutter kaomoji copy mapping.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ToastEvent {
    pub code: ToastCodeDto,
    pub detail: Option<String>,
}
