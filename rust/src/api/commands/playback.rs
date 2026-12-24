//! Playback control, queue mutation, and sleep timer FFI commands.

use crate::api::dto::{ApiError, PlayModeDto, PlaybackStatusDto, QueuePageDto, TrackFilterDto};
use crate::runtime::runtime;

pub fn play() -> Result<(), ApiError> {
    runtime().play()
}

pub fn pause() -> Result<(), ApiError> {
    runtime().pause()
}

pub fn toggle_play_pause() -> Result<PlaybackStatusDto, ApiError> {
    runtime().toggle_play_pause()
}

pub fn stop() -> Result<(), ApiError> {
    runtime().stop()
}

pub fn next_track() -> Result<u64, ApiError> {
    runtime().navigate_next(true)
}

pub fn prev_track() -> Result<u64, ApiError> {
    runtime().navigate_prev()
}

/// Seeks playback to `position_ms`, returning the newly incremented `generation_id`.
pub fn seek_to(position_ms: u64) -> Result<u64, ApiError> {
    runtime().seek_to(position_ms)
}

pub fn set_play_mode(mode: PlayModeDto) -> Result<(), ApiError> {
    runtime().set_play_mode(mode)
}

pub fn set_volume(volume: f32) -> Result<(), ApiError> {
    runtime().set_volume(volume)
}

/// Replaces the active queue with the given track IDs and starts from `start_index`.
pub fn set_queue_and_play(track_ids: Vec<i64>, start_index: u32) -> Result<u64, ApiError> {
    runtime().set_queue_and_play(track_ids, start_index)
}

/// Builds the COMPLETE playback queue directly from a SQLite `TrackFilterDto` (supporting
/// 1k / 10k / 1M+ tracks & `.m3u` playlists with zero truncation!) and starts playing `start_track_id`.
pub fn set_queue_from_filter(filter: TrackFilterDto, start_track_id: i64) -> Result<u64, ApiError> {
    runtime().set_queue_from_filter(filter, start_track_id)
}

/// Queries a paginated slice `[offset, offset + limit)` of the active playback queue.
pub fn query_queue_page(offset: u32, limit: u32) -> Result<QueuePageDto, ApiError> {
    runtime().query_queue_page(offset, limit)
}

pub fn play_queue_index(index: u32) -> Result<u64, ApiError> {
    runtime().play_queue_index(index)
}

pub fn remove_queue_item(index: u32) -> Result<(), ApiError> {
    runtime().remove_queue_item(index)
}

pub fn reorder_queue_item(from_index: u32, to_index: u32) -> Result<(), ApiError> {
    runtime().reorder_queue_item(from_index, to_index)
}

pub fn shuffle_queue() -> Result<u64, ApiError> {
    runtime().shuffle_queue()
}

pub fn set_shuffle_lock(enabled: bool) -> Result<(), ApiError> {
    runtime().set_shuffle_lock(enabled)
}

pub fn get_shuffle_lock() -> Result<bool, ApiError> {
    Ok(runtime().get_shuffle_lock())
}

pub fn append_to_queue(track_id: i64) -> Result<u64, ApiError> {
    runtime().append_to_queue(track_id)
}

pub fn insert_play_next(track_id: i64) -> Result<u64, ApiError> {
    runtime().insert_play_next(track_id)
}

pub fn set_sleep_timer(duration_sec: u32, stop_after_current: bool) -> Result<(), ApiError> {
    runtime().set_sleep_timer(duration_sec, stop_after_current)
}

pub fn cancel_sleep_timer() -> Result<(), ApiError> {
    runtime().cancel_sleep_timer()
}
