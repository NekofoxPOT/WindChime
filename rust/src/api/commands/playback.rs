//! Playback control, queue mutation, and sleep timer FFI commands.

use crate::api::dto::{ApiError, PlayModeDto, PlaybackStatusDto, ToastCodeDto};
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

pub fn play_queue_index(index: u32) -> Result<u64, ApiError> {
    runtime().play_queue_index(index)
}

pub fn remove_queue_item(index: u32) -> Result<(), ApiError> {
    runtime().remove_queue_item(index)
}

pub fn reorder_queue_item(from_index: u32, to_index: u32) -> Result<(), ApiError> {
    runtime().reorder_queue_item(from_index, to_index)
}

pub fn set_sleep_timer(duration_sec: u32, stop_after_current: bool) -> Result<(), ApiError> {
    runtime().set_sleep_timer(duration_sec, stop_after_current)?;
    if stop_after_current {
        runtime().emit_toast(ToastCodeDto::SleepTimerStopAfterCurrent, None);
    }
    Ok(())
}

pub fn cancel_sleep_timer() -> Result<(), ApiError> {
    runtime().cancel_sleep_timer()
}
