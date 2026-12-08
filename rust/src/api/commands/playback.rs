//! Playback control, queue mutation, and sleep timer FFI commands.

use crate::api::dto::{
    ApiError, PlayModeDto, PlaybackStatusDto, QualityBadgeDto, QueueItemDto, ToastCodeDto,
};
use crate::runtime::runtime;

pub fn play() -> Result<(), ApiError> {
    runtime().set_playback_status(PlaybackStatusDto::Playing)
}

pub fn pause() -> Result<(), ApiError> {
    runtime().set_playback_status(PlaybackStatusDto::Paused)
}

pub fn toggle_play_pause() -> Result<PlaybackStatusDto, ApiError> {
    runtime().toggle_play_pause()
}

pub fn stop() -> Result<(), ApiError> {
    runtime().set_playback_status(PlaybackStatusDto::Stopped)
}

pub fn next_track() -> Result<u64, ApiError> {
    // Full queue navigation & Fisher-Yates shuffle state machine wired in G1.
    let gen_id = runtime().bump_generation();
    Ok(gen_id)
}

pub fn prev_track() -> Result<u64, ApiError> {
    // Full queue navigation & Fisher-Yates shuffle state machine wired in G1.
    let gen_id = runtime().bump_generation();
    Ok(gen_id)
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
    let items: Vec<QueueItemDto> = track_ids
        .into_iter()
        .map(|track_id| QueueItemDto {
            track_id,
            title: String::new(),
            artist_display: String::new(),
            duration_ms: 0,
            quality_badge: QualityBadgeDto::Standard,
            thumb_cover_path: None,
        })
        .collect();
    let gen_id = runtime().set_queue_items(items, Some(start_index))?;
    runtime().set_playback_status(PlaybackStatusDto::Playing)?;
    Ok(gen_id)
}

pub fn play_queue_index(index: u32) -> Result<u64, ApiError> {
    let gen_id = runtime().play_queue_index(index)?;
    runtime().set_playback_status(PlaybackStatusDto::Playing)?;
    Ok(gen_id)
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
