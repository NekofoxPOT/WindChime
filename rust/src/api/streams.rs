//! Seven reactive Rust -> Flutter event streams (doc/09 §3).
//!
//! Replaces legacy numeric channel IDs (`712..719`, `812`) with strongly-typed,
//! `generation_id`-guarded streams.

use crate::api::dto::{
    ApiError, LibraryEvent, NowPlayingEvent, PlaybackStateEvent, PositionEvent, QueueEvent,
    SleepTimerEvent, ToastEvent,
};
use crate::frb_generated::StreamSink;
use crate::runtime::runtime;

/// Stream 1: Discrete playback state transitions (status / play mode / favorite / volume).
pub fn stream_playback_state(sink: StreamSink<PlaybackStateEvent>) -> Result<(), ApiError> {
    runtime().register_playback_sink(sink)
}

/// Stream 2: Active track metadata & ambient cover palette (guarded by `generation_id`).
pub fn stream_now_playing(sink: StreamSink<NowPlayingEvent>) -> Result<(), ApiError> {
    runtime().register_now_playing_sink(sink)
}

/// Stream 3: Playback position (200ms while playing; immediate frame on seek).
pub fn stream_position(sink: StreamSink<PositionEvent>) -> Result<(), ApiError> {
    runtime().register_position_sink(sink)
}

/// Stream 4: Queue snapshot and granular delta updates (reorder / remove / clear).
pub fn stream_queue(sink: StreamSink<QueueEvent>) -> Result<(), ApiError> {
    runtime().register_queue_sink(sink)
}

/// Stream 5: Sleep timer countdown (1Hz only while active).
pub fn stream_sleep_timer(sink: StreamSink<SleepTimerEvent>) -> Result<(), ApiError> {
    runtime().register_sleep_timer_sink(sink)
}

/// Stream 6: Library scan progress and selective scope invalidation.
pub fn stream_library_events(sink: StreamSink<LibraryEvent>) -> Result<(), ApiError> {
    runtime().register_library_sink(sink)
}

/// Stream 7: Structured toast event codes mapped to WindChime kaomoji copy on Flutter.
pub fn stream_toast(sink: StreamSink<ToastEvent>) -> Result<(), ApiError> {
    runtime().register_toast_sink(sink)
}
