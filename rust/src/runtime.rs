//! Internal runtime state, live lock-free AudioEngine orchestration, and 7-StreamSink hub
//! backing the `crate::api` FFI contract.

use std::collections::HashMap;
use std::path::PathBuf;
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::{Arc, Mutex, OnceLock};
use std::time::{Duration, SystemTime, UNIX_EPOCH};

use rusqlite::Connection;
use windchime_bridge::audio::{
    self, AudioBackendKind, AudioBufferPreset, AudioEngine, AudioEngineEvent, AudioSrcMode,
    GenerationCounter,
};
use windchime_bridge::core::{
    FailureCircuitBreaker, NavigationOutcome, PlayMode, QueueNavigator, ToastCode,
};
use windchime_bridge::library::{
    self, CoverRecord, LibraryRoot, LibraryRootKind, MiniTrackPreviewRow, QueueItemRow,
    TrackDetailRow,
};
use windchime_bridge::metadata::{AudioFormat, QualityBadge};

use crate::api::commands::library::map_filter;
use crate::api::dto::{
    ApiError, ApiErrorCode, AudioAdvancedOptionsDto, AudioBackendKindDto,
    AudioBackendPreferenceDto, AudioBufferPresetDto, AudioDiagnosticsDto, AudioFormatDto,
    AudioSrcModeDto, CoverPaletteDto, EngineInitReportDto, LibraryEvent, LibraryRootDto,
    LibraryRootKindDto, LibraryScopeDto, MiniTrackPreviewDto, NowPlayingEvent, PlayModeDto,
    PlaybackStateEvent, PlaybackStatusDto, PositionEvent, QualityBadgeDto, QueueEvent,
    QueueItemDto, QueuePageDto, SleepTimerEvent, ToastCodeDto, ToastEvent, TrackDetailDto,
    TrackFilterDto,
};
use crate::frb_generated::StreamSink;

static RUNTIME: OnceLock<EngineRuntime> = OnceLock::new();

pub(crate) fn runtime() -> &'static EngineRuntime {
    RUNTIME.get_or_init(EngineRuntime::new)
}

pub(crate) fn now_unix_ms() -> i64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_millis() as i64)
        .unwrap_or(0)
}

struct DbHandle {
    path: PathBuf,
    cover_cache_dir: PathBuf,
    conn: Connection,
}

/// Queues up to this size inline all `QueueItemDto` metadata in `QueueEvent::Snapshot`;
/// larger queues (1k / 10k / 1M+ tracks) stay ultra-lightweight in Rust (`Vec<i64>`) and
/// stream arbitrary slices on-demand via `query_queue_page` with zero truncation!
const INLINE_QUEUE_SNAPSHOT_LIMIT: usize = 500;
pub(crate) const SETTING_KEY_SLEEP_STOP_AFTER_CURRENT: &str = "sleep.stop_after_current";
pub(crate) const SETTING_KEY_QUEUE_SHUFFLE_LOCK: &str = "queue.shuffle_lock";

struct QueueState {
    track_ids: Vec<i64>,
    navigator: QueueNavigator,
    play_next_insert_offset: usize,
}

pub(crate) struct EngineRuntime {
    generation: GenerationCounter,
    scan_job_seq: AtomicU64,
    active_scans: Mutex<HashMap<u64, Arc<AtomicBool>>>,
    db: Mutex<Option<DbHandle>>,
    audio_engine: OnceLock<AudioEngine>,
    ticker_started: AtomicBool,
    breaker: Mutex<FailureCircuitBreaker>,
    playback: Mutex<PlaybackStateEvent>,
    now_playing: Mutex<NowPlayingEvent>,
    position: Mutex<PositionEvent>,
    queue: Mutex<QueueState>,
    sleep_timer: Mutex<SleepTimerEvent>,
    sleep_stop_after_current_pref: AtomicBool,
    sleep_waiting_track_end: AtomicBool,
    shuffle_lock: AtomicBool,
    pending_resume_position_ms: AtomicU64,
    queue_dirty: AtomicBool,
    state_dirty: AtomicBool,
    backend_pref: Mutex<AudioBackendPreferenceDto>,
    audio_options: Mutex<AudioAdvancedOptionsDto>,
    playback_sink: Mutex<Option<StreamSink<PlaybackStateEvent>>>,
    now_playing_sink: Mutex<Option<StreamSink<NowPlayingEvent>>>,
    position_sink: Mutex<Option<StreamSink<PositionEvent>>>,
    queue_sink: Mutex<Option<StreamSink<QueueEvent>>>,
    sleep_timer_sink: Mutex<Option<StreamSink<SleepTimerEvent>>>,
    library_sink: Mutex<Option<StreamSink<LibraryEvent>>>,
    toast_sink: Mutex<Option<StreamSink<ToastEvent>>>,
}

impl EngineRuntime {
    fn new() -> Self {
        let seed = now_unix_ms().unsigned_abs().max(1);
        Self {
            generation: GenerationCounter::new(1),
            scan_job_seq: AtomicU64::new(0),
            active_scans: Mutex::new(HashMap::new()),
            db: Mutex::new(None),
            audio_engine: OnceLock::new(),
            ticker_started: AtomicBool::new(false),
            breaker: Mutex::new(FailureCircuitBreaker::new()),
            playback: Mutex::new(PlaybackStateEvent {
                status: PlaybackStatusDto::Stopped,
                play_mode: PlayModeDto::ListLoop,
                is_favorite: false,
                volume: 1.0,
                generation_id: 1,
            }),
            now_playing: Mutex::new(NowPlayingEvent {
                generation_id: 1,
                queue_index: None,
                track: None,
                cover_palette: None,
                prev_track: None,
                next_track: None,
            }),
            position: Mutex::new(PositionEvent {
                generation_id: 1,
                position_ms: 0,
                duration_ms: 0,
            }),
            queue: Mutex::new(QueueState {
                track_ids: Vec::new(),
                navigator: QueueNavigator::new(seed),
                play_next_insert_offset: 0,
            }),
            sleep_timer: Mutex::new(SleepTimerEvent {
                active: false,
                remaining_sec: 0,
                stop_after_current: false,
            }),
            sleep_stop_after_current_pref: AtomicBool::new(false),
            sleep_waiting_track_end: AtomicBool::new(false),
            shuffle_lock: AtomicBool::new(false),
            pending_resume_position_ms: AtomicU64::new(0),
            queue_dirty: AtomicBool::new(false),
            state_dirty: AtomicBool::new(false),
            backend_pref: Mutex::new(AudioBackendPreferenceDto::AAudio),
            audio_options: Mutex::new(default_audio_options()),
            playback_sink: Mutex::new(None),
            now_playing_sink: Mutex::new(None),
            position_sink: Mutex::new(None),
            queue_sink: Mutex::new(None),
            sleep_timer_sink: Mutex::new(None),
            library_sink: Mutex::new(None),
            toast_sink: Mutex::new(None),
        }
    }

    fn ensure_ticker_started(&self) {
        if !self.ticker_started.swap(true, Ordering::AcqRel) {
            let _ = std::thread::Builder::new()
                .name("windchime-ticker".to_string())
                .spawn(|| {
                    run_ticker_loop();
                });
        }
    }

    fn ensure_audio_engine(&'static self) -> &'static AudioEngine {
        let engine = self.audio_engine.get_or_init(|| {
            let preferred = self
                .backend_pref
                .lock()
                .map(|g| map_pref_to_backend_kind(*g))
                .unwrap_or(AudioBackendKind::AAudio);
            let engine = AudioEngine::spawn_platform_with_backend(preferred, |event| {
                runtime().handle_audio_engine_event(event);
            });
            if let Ok(opts) = self.audio_options.lock() {
                engine.set_audio_options(
                    opts.fade_enabled,
                    opts.fade_duration_ms,
                    map_buffer_preset_to_domain(opts.buffer_preset),
                    opts.custom_buffer_ms,
                    map_src_mode_to_domain(opts.src_mode),
                );
            }
            engine
        });

        self.ensure_ticker_started();

        engine
    }

    fn handle_audio_engine_event(&'static self, event: AudioEngineEvent) {
        match event {
            AudioEngineEvent::TrackStarted {
                generation_id,
                duration_ms,
                ..
            } => {
                if let Ok(mut b) = self.breaker.lock() {
                    b.record_success();
                }
                // CRITICAL: NEVER emit a `PositionEvent` with a `generation_id` ahead of
                // `self.current_generation()`, otherwise `run_ticker_loop()` would emit stale
                // generation IDs that Flutter drops forever (progress bar freeze after gapless)!
                let effective_gen = self.ensure_generation_at_least(generation_id);
                if let Ok(mut pos) = self.position.lock() {
                    pos.generation_id = effective_gen;
                    if duration_ms > 0 {
                        pos.duration_ms = duration_ms;
                    }
                    self.emit_position(*pos);
                }
            }
            AudioEngineEvent::TrackEnded {
                gapless_transitioned,
                ..
            } => {
                // If sleep timer expired with `stop_after_current`, halt cleanly here after the
                // final song finishes draining (overrides SingleLoop / ListLoop / Shuffle).
                if self.sleep_waiting_track_end.swap(false, Ordering::AcqRel) {
                    if let Some(engine) = self.audio_engine.get() {
                        engine.stop();
                    }
                    self.pending_resume_position_ms.store(0, Ordering::Release);
                    if let Ok(mut pos) = self.position.lock() {
                        pos.generation_id = self.current_generation();
                        pos.position_ms = 0;
                        self.emit_position(*pos);
                    }
                    let _ = self.set_playback_status(PlaybackStatusDto::Ended);
                    self.persist_playback_snapshot(false);
                    let _ = self.cancel_sleep_timer();
                    self.emit_toast(ToastCodeDto::SleepTimerPaused, None);
                    return;
                }

                if gapless_transitioned {
                    // Decoder already switched to next track; sync queue cursor & NowPlaying
                    let _ = self.advance_cursor_after_gapless();
                } else {
                    let gapless_on = self
                        .audio_options
                        .lock()
                        .map(|o| o.gapless_enabled)
                        .unwrap_or(true);
                    if !gapless_on {
                        std::thread::sleep(Duration::from_millis(180));
                    }
                    let _ = self.navigate_next(false);
                }
            }
            AudioEngineEvent::TrackError { message, .. } => {
                let tripped = self
                    .breaker
                    .lock()
                    .map(|mut b| b.record_failure())
                    .unwrap_or(true);
                if tripped {
                    if let Ok(mut b) = self.breaker.lock() {
                        b.record_success();
                    }
                    let _ = self.stop();
                    self.emit_toast(ToastCodeDto::CircuitBreakerTripped, Some(message));
                } else {
                    self.emit_toast(ToastCodeDto::TrackLoadFailedSkipping, Some(message));
                    let _ = self.navigate_next(false);
                }
            }
        }
    }

    fn advance_cursor_after_gapless(&'static self) -> Result<(), ApiError> {
        let (next_idx, toast) = {
            let mut q = self
                .queue
                .lock()
                .map_err(|_| ApiError::internal("queue mutex poisoned"))?;
            q.play_next_insert_offset = 0;
            match q.navigator.next(false) {
                NavigationOutcome::Select { queue_index, toast } => (Some(queue_index), toast),
                NavigationOutcome::StopPlayback { toast } => (None, toast),
                NavigationOutcome::Empty => (None, None),
            }
        };
        if let Some(t) = toast {
            self.emit_toast(map_toast_code(t), None);
        }
        if let Some(idx) = next_idx {
            // Bump generation cleanly on gapless switch so NowPlaying, PlaybackState,
            // TrackStarted, and the 5Hz Position ticker stay strictly synchronized!
            let gen_id = self.bump_generation();
            self.publish_now_playing_for_index(idx, gen_id, 0)?;
            self.schedule_gapless_preload();
            self.persist_playback_snapshot(false);
        }
        Ok(())
    }

    pub(crate) fn current_generation(&self) -> u64 {
        self.generation.current()
    }

    pub(crate) fn bump_generation(&self) -> u64 {
        self.generation.bump()
    }

    pub(crate) fn ensure_generation_at_least(&self, min_gen: u64) -> u64 {
        self.generation.ensure_at_least(min_gen)
    }

    pub(crate) fn next_scan_job_id(&self) -> u64 {
        self.scan_job_seq.fetch_add(1, Ordering::AcqRel) + 1
    }

    pub(crate) fn init_engine(
        &self,
        db_path: String,
        cover_cache_dir: String,
    ) -> Result<EngineInitReportDto, ApiError> {
        if db_path.trim().is_empty() || cover_cache_dir.trim().is_empty() {
            return Err(ApiError::invalid_argument(
                "db_path and cover_cache_dir must not be empty",
            ));
        }

        let db_path_buf = PathBuf::from(&db_path);
        let cache_dir_buf = PathBuf::from(&cover_cache_dir);
        std::fs::create_dir_all(&cache_dir_buf).map_err(|e| ApiError::storage(e.to_string()))?;

        // Warm Activity re-attach guard (W48 / 流体 #6):
        // When Android recreates MainActivity (e.g. OEM theme/font reload) while this process
        // and Rust AudioEngine are already alive, NEVER clobber live Playing state or queue
        // with `restore_playback_snapshot()`, and signal Flutter to skip `scanOnLaunch`!
        {
            let guard = self
                .db
                .lock()
                .map_err(|_| ApiError::internal("db mutex poisoned"))?;
            if let Some(existing) = guard.as_ref() {
                if existing.path == db_path_buf {
                    let root_count = library::list_library_roots(&existing.conn)
                        .map(|r| r.len() as u32)
                        .unwrap_or(0);
                    return Ok(EngineInitReportDto {
                        db_path,
                        cover_cache_dir,
                        schema_version: library::SCHEMA_VERSION,
                        root_count,
                        was_warm_reattach: true,
                    });
                }
            }
        }

        let conn =
            library::open_database(&db_path_buf).map_err(|e| ApiError::storage(e.to_string()))?;
        let roots =
            library::list_library_roots(&conn).map_err(|e| ApiError::storage(e.to_string()))?;
        self.apply_runtime_prefs_from_conn(&conn)?;

        let mut guard = self
            .db
            .lock()
            .map_err(|_| ApiError::internal("db mutex poisoned"))?;
        *guard = Some(DbHandle {
            path: db_path_buf,
            cover_cache_dir: cache_dir_buf,
            conn,
        });
        drop(guard);

        // Restore last saved playback queue, play mode, volume, active track & position snapshot
        // so cold-launching the app picks up right where the user left off!
        self.restore_playback_snapshot();

        Ok(EngineInitReportDto {
            db_path,
            cover_cache_dir,
            schema_version: library::SCHEMA_VERSION,
            root_count: roots.len() as u32,
            was_warm_reattach: false,
        })
    }

    /// Persists playback state & dirty queue snapshot to SQLite WAL (`play_queue` + `app_kv`).
    /// Triggered immediately on discrete user mutations AND every 10 seconds during playback!
    pub(crate) fn persist_playback_snapshot(&self, force_queue: bool) {
        let should_save_queue = force_queue || self.queue_dirty.swap(false, Ordering::AcqRel);
        self.state_dirty.store(false, Ordering::Release);

        let (track_ids_opt, current_idx, play_mode, volume, pos_ms) = {
            let q = match self.queue.lock() {
                Ok(g) => g,
                Err(_) => return,
            };
            let pb = match self.playback.lock() {
                Ok(g) => g,
                Err(_) => return,
            };
            let pos = match self.position.lock() {
                Ok(g) => g,
                Err(_) => return,
            };
            let ids = should_save_queue.then(|| q.track_ids.clone());
            (
                ids,
                q.navigator.current_index(),
                pb.play_mode,
                pb.volume,
                pos.position_ms,
            )
        };

        let ts = now_unix_ms();
        let mode_str = play_mode_to_str(play_mode);
        let idx_str = current_idx.map(|i| i.to_string()).unwrap_or_default();
        let pos_str = pos_ms.to_string();
        let vol_str = format!("{volume:.4}");

        let _ = self.with_db_mut(|conn| {
            if let Some(ids) = track_ids_opt.as_deref() {
                library::save_play_queue(conn, ids)
                    .map_err(|e| ApiError::storage(e.to_string()))?;
            }
            library::set_kv(conn, "playback.current_index", &idx_str, ts)
                .map_err(|e| ApiError::storage(e.to_string()))?;
            library::set_kv(conn, "playback.position_ms", &pos_str, ts)
                .map_err(|e| ApiError::storage(e.to_string()))?;
            library::set_kv(conn, "playback.play_mode", mode_str, ts)
                .map_err(|e| ApiError::storage(e.to_string()))?;
            library::set_kv(conn, "playback.volume", &vol_str, ts)
                .map_err(|e| ApiError::storage(e.to_string()))?;
            Ok(())
        });
    }

    /// Restores the last saved queue, play mode, volume, active track & seek offset from SQLite.
    fn restore_playback_snapshot(&self) {
        let loaded = self.with_db(|conn| {
            let ids =
                library::load_play_queue(conn).map_err(|e| ApiError::storage(e.to_string()))?;
            let idx_raw = library::get_kv(conn, "playback.current_index")
                .map_err(|e| ApiError::storage(e.to_string()))?;
            let pos_raw = library::get_kv(conn, "playback.position_ms")
                .map_err(|e| ApiError::storage(e.to_string()))?;
            let mode_raw = library::get_kv(conn, "playback.play_mode")
                .map_err(|e| ApiError::storage(e.to_string()))?;
            let vol_raw = library::get_kv(conn, "playback.volume")
                .map_err(|e| ApiError::storage(e.to_string()))?;
            Ok((ids, idx_raw, pos_raw, mode_raw, vol_raw))
        });

        let Ok((saved_ids, idx_raw, pos_raw, mode_raw, vol_raw)) = loaded else {
            return;
        };

        let restored_mode = mode_raw
            .as_deref()
            .map(parse_play_mode)
            .unwrap_or(PlayModeDto::ListLoop);
        let restored_vol = vol_raw
            .as_deref()
            .and_then(|s| s.parse::<f32>().ok())
            .filter(|v| v.is_finite())
            .map(|v| v.clamp(0.0, 1.0))
            .unwrap_or(1.0);
        let restored_pos_ms = pos_raw
            .as_deref()
            .and_then(|s| s.parse::<u64>().ok())
            .unwrap_or(0);

        let domain_mode = map_play_mode_to_domain(restored_mode);
        let gen_id = self.bump_generation();

        if saved_ids.is_empty() {
            if let Ok(mut q) = self.queue.lock() {
                q.track_ids.clear();
                q.play_next_insert_offset = 0;
                q.navigator.set_mode(domain_mode);
                q.navigator.set_queue(0, None);
            }
            if let Ok(mut pb) = self.playback.lock() {
                pb.status = PlaybackStatusDto::Stopped;
                pb.play_mode = restored_mode;
                pb.volume = restored_vol;
                pb.is_favorite = false;
                pb.generation_id = gen_id;
            }
            if let Ok(mut np) = self.now_playing.lock() {
                *np = NowPlayingEvent {
                    generation_id: gen_id,
                    queue_index: None,
                    track: None,
                    cover_palette: None,
                    prev_track: None,
                    next_track: None,
                };
            }
            if let Ok(mut pos) = self.position.lock() {
                *pos = PositionEvent {
                    generation_id: gen_id,
                    position_ms: 0,
                    duration_ms: 0,
                };
            }
            self.pending_resume_position_ms.store(0, Ordering::Release);
            return;
        }

        let restored_idx = idx_raw
            .as_deref()
            .and_then(|s| s.parse::<usize>().ok())
            .unwrap_or(0)
            .min(saved_ids.len() - 1);

        if let Ok(mut q) = self.queue.lock() {
            q.play_next_insert_offset = 0;
            q.navigator.set_mode(domain_mode);
            q.navigator.set_queue(saved_ids.len(), Some(restored_idx));
            q.track_ids = saved_ids;
        }
        if let Ok(mut pb) = self.playback.lock() {
            pb.status = PlaybackStatusDto::Paused;
            pb.play_mode = restored_mode;
            pb.volume = restored_vol;
            pb.generation_id = gen_id;
        }

        self.pending_resume_position_ms
            .store(restored_pos_ms, Ordering::Release);
        let _ = self.publish_now_playing_for_index(restored_idx, gen_id, restored_pos_ms);
        if let Ok(snap_ev) = self.build_queue_snapshot_event(gen_id) {
            self.emit_queue(snap_ev);
        }
    }

    /// Wipes all cached covers, database rows, playback state & preferences back to fresh install.
    pub(crate) fn reset_app_data(&'static self) -> Result<(), ApiError> {
        // 1. Cancel any running background library scans
        if let Ok(map) = self.active_scans.lock() {
            for flag in map.values() {
                flag.store(true, Ordering::Release);
            }
        }
        // 2. Halt audio engine, sleep timer & circuit breaker
        if let Some(engine) = self.audio_engine.get() {
            engine.stop();
        }
        self.sleep_stop_after_current_pref
            .store(false, Ordering::Release);
        self.shuffle_lock.store(false, Ordering::Release);
        let _ = self.cancel_sleep_timer();
        if let Ok(mut b) = self.breaker.lock() {
            b.record_success();
        }
        self.pending_resume_position_ms.store(0, Ordering::Release);
        self.queue_dirty.store(false, Ordering::Release);
        self.state_dirty.store(false, Ordering::Release);

        // 3. Wipe SQLite tables & cover cache files
        let (_, cover_cache_dir) = self.db_paths()?;
        self.with_db_mut(|conn| {
            library::reset_all_data(conn).map_err(|e| ApiError::storage(e.to_string()))
        })?;
        if cover_cache_dir.exists() {
            let _ = std::fs::remove_dir_all(&cover_cache_dir);
        }
        let _ = std::fs::create_dir_all(&cover_cache_dir);

        // 4. Reset in-memory playback & queue state and broadcast clean events
        let gen_id = self.bump_generation();
        if let Ok(mut q) = self.queue.lock() {
            q.track_ids.clear();
            q.play_next_insert_offset = 0;
            q.navigator.set_mode(PlayMode::ListLoop);
            q.navigator.set_queue(0, None);
        }
        if let Ok(mut pref) = self.backend_pref.lock() {
            *pref = AudioBackendPreferenceDto::AAudio;
        }
        let defaults = default_audio_options();
        if let Ok(mut opts) = self.audio_options.lock() {
            *opts = defaults;
        }
        if let Some(engine) = self.audio_engine.get() {
            engine.switch_backend(AudioBackendKind::AAudio);
            engine.set_audio_options(
                defaults.fade_enabled,
                defaults.fade_duration_ms,
                map_buffer_preset_to_domain(defaults.buffer_preset),
                defaults.custom_buffer_ms,
                map_src_mode_to_domain(defaults.src_mode),
            );
        }
        let pb_ev = PlaybackStateEvent {
            status: PlaybackStatusDto::Stopped,
            play_mode: PlayModeDto::ListLoop,
            is_favorite: false,
            volume: 1.0,
            generation_id: gen_id,
        };
        if let Ok(mut pb) = self.playback.lock() {
            *pb = pb_ev.clone();
        }
        let np_ev = NowPlayingEvent {
            generation_id: gen_id,
            queue_index: None,
            track: None,
            cover_palette: None,
            prev_track: None,
            next_track: None,
        };
        if let Ok(mut np) = self.now_playing.lock() {
            *np = np_ev.clone();
        }
        let pos_ev = PositionEvent {
            generation_id: gen_id,
            position_ms: 0,
            duration_ms: 0,
        };
        if let Ok(mut pos) = self.position.lock() {
            *pos = pos_ev;
        }

        self.emit_queue(QueueEvent::Cleared {
            generation_id: gen_id,
        });
        self.emit_now_playing(np_ev);
        self.emit_playback(pb_ev);
        self.emit_position(pos_ev);
        self.emit_library_updated(vec![
            LibraryScopeDto::Tracks,
            LibraryScopeDto::Favorites,
            LibraryScopeDto::Roots,
            LibraryScopeDto::Playlists,
            LibraryScopeDto::Settings,
        ]);
        Ok(())
    }

    pub(crate) fn apply_runtime_prefs_from_conn(&self, conn: &Connection) -> Result<(), ApiError> {
        let saved_backend = library::get_kv(conn, "audio.backend_preference")
            .map_err(|e| ApiError::storage(e.to_string()))?;
        let parsed_backend = if !audio::is_aaudio_supported_on_device() {
            AudioBackendPreferenceDto::OpenSlEs
        } else {
            match saved_backend.as_deref() {
                Some("opensles") => AudioBackendPreferenceDto::OpenSlEs,
                _ => AudioBackendPreferenceDto::AAudio,
            }
        };
        if let Ok(mut pref) = self.backend_pref.lock() {
            *pref = parsed_backend;
        }
        if let Some(engine) = self.audio_engine.get() {
            engine.switch_backend(map_pref_to_backend_kind(parsed_backend));
        }

        let saved_stop_after_current = library::get_kv(conn, SETTING_KEY_SLEEP_STOP_AFTER_CURRENT)
            .map_err(|e| ApiError::storage(e.to_string()))?
            .as_deref()
            .is_some_and(|v| v == "true" || v == "1");
        self.sleep_stop_after_current_pref
            .store(saved_stop_after_current, Ordering::Release);
        if let Ok(mut timer) = self.sleep_timer.lock() {
            timer.stop_after_current = saved_stop_after_current;
        }

        let saved_shuffle_lock = library::get_kv(conn, SETTING_KEY_QUEUE_SHUFFLE_LOCK)
            .map_err(|e| ApiError::storage(e.to_string()))?
            .as_deref()
            .is_some_and(|v| v == "true" || v == "1");
        self.shuffle_lock
            .store(saved_shuffle_lock, Ordering::Release);

        let gapless_enabled = library::get_kv(conn, "audio.gapless_enabled")
            .map_err(|e| ApiError::storage(e.to_string()))?
            .as_deref()
            .map(|v| v != "false" && v != "0")
            .unwrap_or(true);
        let fade_enabled = library::get_kv(conn, "audio.fade_enabled")
            .map_err(|e| ApiError::storage(e.to_string()))?
            .as_deref()
            .is_some_and(|v| v == "true" || v == "1");
        let fade_duration_ms = library::get_kv(conn, "audio.fade_duration_ms")
            .map_err(|e| ApiError::storage(e.to_string()))?
            .and_then(|v| v.parse::<u32>().ok())
            .unwrap_or(250)
            .clamp(5, 1_000);
        let buffer_preset = library::get_kv(conn, "audio.buffer_preset")
            .map_err(|e| ApiError::storage(e.to_string()))?
            .as_deref()
            .map(parse_buffer_preset)
            .unwrap_or(AudioBufferPresetDto::Balanced);
        let custom_buffer_ms = library::get_kv(conn, "audio.custom_buffer_ms")
            .map_err(|e| ApiError::storage(e.to_string()))?
            .and_then(|v| v.parse::<u32>().ok())
            .unwrap_or(80)
            .clamp(20, 500);
        let src_mode = library::get_kv(conn, "audio.src_mode")
            .map_err(|e| ApiError::storage(e.to_string()))?
            .as_deref()
            .map(parse_src_mode)
            .unwrap_or(AudioSrcModeDto::Disabled);
        let shuffle_keep_current_first = library::get_kv(conn, "audio.shuffle_keep_current_first")
            .map_err(|e| ApiError::storage(e.to_string()))?
            .as_deref()
            .is_some_and(|v| v == "true" || v == "1");
        let loaded_opts = AudioAdvancedOptionsDto {
            gapless_enabled,
            fade_enabled,
            fade_duration_ms,
            buffer_preset,
            custom_buffer_ms,
            src_mode,
            shuffle_keep_current_first,
        };
        if let Ok(mut opts) = self.audio_options.lock() {
            *opts = loaded_opts;
        }
        if let Some(engine) = self.audio_engine.get() {
            engine.set_audio_options(
                loaded_opts.fade_enabled,
                loaded_opts.fade_duration_ms,
                map_buffer_preset_to_domain(loaded_opts.buffer_preset),
                loaded_opts.custom_buffer_ms,
                map_src_mode_to_domain(loaded_opts.src_mode),
            );
        }
        Ok(())
    }

    pub(crate) fn sync_runtime_prefs_from_db(&self) {
        let _ = self.with_db(|conn| self.apply_runtime_prefs_from_conn(conn));
    }

    pub(crate) fn with_db<T>(
        &self,
        f: impl FnOnce(&Connection) -> Result<T, ApiError>,
    ) -> Result<T, ApiError> {
        let guard = self
            .db
            .lock()
            .map_err(|_| ApiError::internal("db mutex poisoned"))?;
        let handle = guard.as_ref().ok_or_else(ApiError::not_initialized)?;
        let _ = (&handle.path, &handle.cover_cache_dir);
        f(&handle.conn)
    }

    pub(crate) fn with_db_mut<T>(
        &self,
        f: impl FnOnce(&mut Connection) -> Result<T, ApiError>,
    ) -> Result<T, ApiError> {
        let mut guard = self
            .db
            .lock()
            .map_err(|_| ApiError::internal("db mutex poisoned"))?;
        let handle = guard.as_mut().ok_or_else(ApiError::not_initialized)?;
        f(&mut handle.conn)
    }

    pub(crate) fn db_paths(&self) -> Result<(PathBuf, PathBuf), ApiError> {
        let guard = self
            .db
            .lock()
            .map_err(|_| ApiError::internal("db mutex poisoned"))?;
        let handle = guard.as_ref().ok_or_else(ApiError::not_initialized)?;
        Ok((handle.path.clone(), handle.cover_cache_dir.clone()))
    }

    pub(crate) fn start_background_scan(&self, full_rescan: bool) -> Result<u64, ApiError> {
        let (db_path, cover_cache_dir) = self.db_paths()?;
        let job_id = self.next_scan_job_id();
        let cancel_flag = Arc::new(AtomicBool::new(false));
        {
            let mut map = self
                .active_scans
                .lock()
                .map_err(|_| ApiError::internal("active_scans mutex poisoned"))?;
            map.insert(job_id, Arc::clone(&cancel_flag));
        }

        self.emit_library_event(LibraryEvent::ScanStarted {
            job_id,
            full_rescan,
        });

        let cancel_for_thread = Arc::clone(&cancel_flag);
        std::thread::Builder::new()
            .name(format!("windchime-scan-{job_id}"))
            .spawn(move || {
                let rt = runtime();
                let result = library::open_database(&db_path).and_then(|mut conn| {
                    library::scan_library(
                        &mut conn,
                        &cover_cache_dir,
                        full_rescan,
                        &cancel_for_thread,
                        |progress| {
                            rt.emit_library_event(LibraryEvent::ScanProgress {
                                job_id,
                                scanned: progress.scanned,
                                total: progress.total,
                                current_file: progress.current_file,
                            });
                        },
                    )
                });

                if let Ok(mut map) = rt.active_scans.lock() {
                    map.remove(&job_id);
                }

                match result {
                    Ok(report) if report.cancelled => {
                        rt.emit_library_event(LibraryEvent::ScanCancelled { job_id });
                    }
                    Ok(report) => {
                        rt.emit_library_event(LibraryEvent::ScanCompleted {
                            job_id,
                            added: report.added,
                            updated: report.updated,
                            removed: report.removed,
                            skipped: report.skipped,
                            duration_ms: report.duration_ms,
                        });
                        rt.emit_library_updated(vec![
                            LibraryScopeDto::Tracks,
                            LibraryScopeDto::Playlists,
                        ]);
                        rt.emit_toast(ToastCodeDto::ScanCompleted, None);
                    }
                    Err(_) => {
                        rt.emit_library_event(LibraryEvent::ScanCancelled { job_id });
                    }
                }
            })
            .map_err(|e| ApiError::internal(format!("failed to spawn scan thread: {e}")))?;

        Ok(job_id)
    }

    pub(crate) fn cancel_background_scan(&self, job_id: u64) -> Result<(), ApiError> {
        if let Ok(map) = self.active_scans.lock() {
            if let Some(flag) = map.get(&job_id) {
                flag.store(true, Ordering::Release);
            }
        }
        Ok(())
    }

    // ------------------------------------------------------------------------
    // Stream registration (immediately replays latest snapshot where applicable)
    // ------------------------------------------------------------------------

    pub(crate) fn register_playback_sink(
        &self,
        sink: StreamSink<PlaybackStateEvent>,
    ) -> Result<(), ApiError> {
        let snapshot = self
            .playback
            .lock()
            .map_err(|_| ApiError::internal("playback mutex poisoned"))?
            .clone();
        let _ = sink.add(snapshot);
        *self
            .playback_sink
            .lock()
            .map_err(|_| ApiError::internal("playback sink mutex poisoned"))? = Some(sink);
        Ok(())
    }

    pub(crate) fn register_now_playing_sink(
        &self,
        sink: StreamSink<NowPlayingEvent>,
    ) -> Result<(), ApiError> {
        let snapshot = self
            .now_playing
            .lock()
            .map_err(|_| ApiError::internal("now_playing mutex poisoned"))?
            .clone();
        let _ = sink.add(snapshot);
        *self
            .now_playing_sink
            .lock()
            .map_err(|_| ApiError::internal("now_playing sink mutex poisoned"))? = Some(sink);
        Ok(())
    }

    pub(crate) fn register_position_sink(
        &self,
        sink: StreamSink<PositionEvent>,
    ) -> Result<(), ApiError> {
        let snapshot = *self
            .position
            .lock()
            .map_err(|_| ApiError::internal("position mutex poisoned"))?;
        let _ = sink.add(snapshot);
        *self
            .position_sink
            .lock()
            .map_err(|_| ApiError::internal("position sink mutex poisoned"))? = Some(sink);
        Ok(())
    }

    pub(crate) fn register_queue_sink(&self, sink: StreamSink<QueueEvent>) -> Result<(), ApiError> {
        let snapshot = self.build_queue_snapshot_event(self.current_generation())?;
        let _ = sink.add(snapshot);
        *self
            .queue_sink
            .lock()
            .map_err(|_| ApiError::internal("queue sink mutex poisoned"))? = Some(sink);
        Ok(())
    }

    fn resolve_queue_items(&self, ids: &[i64]) -> Vec<QueueItemDto> {
        if ids.is_empty() {
            return Vec::new();
        }
        let fetched = self
            .with_db(|conn| {
                library::get_queue_items_by_ids(conn, ids)
                    .map_err(|e| ApiError::storage(e.to_string()))
            })
            .ok();

        match fetched {
            Some(rows) => ids
                .iter()
                .zip(rows)
                .map(|(&tid, opt)| match opt {
                    Some(row) => map_queue_item(row),
                    None => placeholder_queue_item(tid),
                })
                .collect(),
            None => ids.iter().map(|&tid| placeholder_queue_item(tid)).collect(),
        }
    }

    fn build_queue_snapshot_event(&self, gen_id: u64) -> Result<QueueEvent, ApiError> {
        let (inline_ids, total_count, current_index) = {
            let guard = self
                .queue
                .lock()
                .map_err(|_| ApiError::internal("queue mutex poisoned"))?;
            let total = guard.track_ids.len();
            let inline = if total <= INLINE_QUEUE_SNAPSHOT_LIMIT {
                guard.track_ids.clone()
            } else {
                Vec::new()
            };
            (
                inline,
                total as u32,
                guard.navigator.current_index().map(|i| i as u32),
            )
        };
        let items = self.resolve_queue_items(&inline_ids);
        Ok(QueueEvent::Snapshot {
            items,
            total_count,
            current_index,
            generation_id: gen_id,
        })
    }

    pub(crate) fn register_sleep_timer_sink(
        &self,
        sink: StreamSink<SleepTimerEvent>,
    ) -> Result<(), ApiError> {
        let snapshot = *self
            .sleep_timer
            .lock()
            .map_err(|_| ApiError::internal("sleep_timer mutex poisoned"))?;
        let _ = sink.add(snapshot);
        *self
            .sleep_timer_sink
            .lock()
            .map_err(|_| ApiError::internal("sleep_timer sink mutex poisoned"))? = Some(sink);
        Ok(())
    }

    pub(crate) fn register_library_sink(
        &self,
        sink: StreamSink<LibraryEvent>,
    ) -> Result<(), ApiError> {
        *self
            .library_sink
            .lock()
            .map_err(|_| ApiError::internal("library sink mutex poisoned"))? = Some(sink);
        Ok(())
    }

    pub(crate) fn register_toast_sink(&self, sink: StreamSink<ToastEvent>) -> Result<(), ApiError> {
        *self
            .toast_sink
            .lock()
            .map_err(|_| ApiError::internal("toast sink mutex poisoned"))? = Some(sink);
        Ok(())
    }

    // ------------------------------------------------------------------------
    // Event emitters
    // ------------------------------------------------------------------------

    fn emit_playback(&self, event: PlaybackStateEvent) {
        if let Ok(mut guard) = self.playback_sink.lock() {
            if let Some(sink) = guard.as_ref() {
                if sink.add(event).is_err() {
                    *guard = None;
                }
            }
        }
    }

    fn emit_now_playing(&self, event: NowPlayingEvent) {
        if let Ok(mut guard) = self.now_playing_sink.lock() {
            if let Some(sink) = guard.as_ref() {
                if sink.add(event).is_err() {
                    *guard = None;
                }
            }
        }
    }

    fn emit_position(&self, event: PositionEvent) {
        if let Ok(mut guard) = self.position_sink.lock() {
            if let Some(sink) = guard.as_ref() {
                if sink.add(event).is_err() {
                    *guard = None;
                }
            }
        }
    }

    fn emit_queue(&self, event: QueueEvent) {
        if let Ok(mut guard) = self.queue_sink.lock() {
            if let Some(sink) = guard.as_ref() {
                if sink.add(event).is_err() {
                    *guard = None;
                }
            }
        }
    }

    fn emit_sleep_timer(&self, event: SleepTimerEvent) {
        if let Ok(mut guard) = self.sleep_timer_sink.lock() {
            if let Some(sink) = guard.as_ref() {
                if sink.add(event).is_err() {
                    *guard = None;
                }
            }
        }
    }

    pub(crate) fn emit_library_updated(&self, scopes: Vec<LibraryScopeDto>) {
        if let Ok(mut guard) = self.library_sink.lock() {
            if let Some(sink) = guard.as_ref() {
                if sink
                    .add(LibraryEvent::LibraryUpdated {
                        changed_scopes: scopes,
                    })
                    .is_err()
                {
                    *guard = None;
                }
            }
        }
    }

    pub(crate) fn emit_library_event(&self, event: LibraryEvent) {
        if let Ok(mut guard) = self.library_sink.lock() {
            if let Some(sink) = guard.as_ref() {
                if sink.add(event).is_err() {
                    *guard = None;
                }
            }
        }
    }

    pub(crate) fn emit_toast(&self, code: ToastCodeDto, detail: Option<String>) {
        if let Ok(mut guard) = self.toast_sink.lock() {
            if let Some(sink) = guard.as_ref() {
                if sink.add(ToastEvent { code, detail }).is_err() {
                    *guard = None;
                }
            }
        }
    }

    // ------------------------------------------------------------------------
    // Live Playback, Queue, Seek, Gapless & Sleep Timer Controls
    // ------------------------------------------------------------------------

    fn has_loaded_track(&self) -> bool {
        self.queue
            .lock()
            .ok()
            .is_some_and(|q| !q.track_ids.is_empty() && q.navigator.current_index().is_some())
    }

    pub(crate) fn play(&'static self) -> Result<(), ApiError> {
        // Exact original behavior: clicking Play when no track is loaded MUST be a no-op!
        if !self.has_loaded_track() {
            return Ok(());
        }

        let needs_reload = self
            .playback
            .lock()
            .map(|s| {
                matches!(
                    s.status,
                    PlaybackStatusDto::Stopped | PlaybackStatusDto::Ended
                )
            })
            .unwrap_or(false)
            || self.audio_engine.get().is_none()
            || self.pending_resume_position_ms.load(Ordering::Acquire) > 0;

        if needs_reload {
            let current_idx = self
                .queue
                .lock()
                .ok()
                .and_then(|q| q.navigator.current_index());
            if let Some(idx) = current_idx {
                let gen_id = self.bump_generation();
                let start_pos_ms = self.pending_resume_position_ms.swap(0, Ordering::AcqRel);
                return self.load_queue_index_into_engine_at(idx, gen_id, start_pos_ms);
            }
        }

        if let Some(engine) = self.audio_engine.get() {
            engine.play();
        }
        self.set_playback_status(PlaybackStatusDto::Playing)
    }

    pub(crate) fn pause(&'static self) -> Result<(), ApiError> {
        if !self.has_loaded_track() {
            return Ok(());
        }
        if let Some(engine) = self.audio_engine.get() {
            engine.pause();
        }
        let res = self.set_playback_status(PlaybackStatusDto::Paused);
        self.persist_playback_snapshot(false);
        res
    }

    pub(crate) fn stop(&'static self) -> Result<(), ApiError> {
        self.cancel_waiting_sleep_timer_on_track_switch();
        if let Ok(mut q) = self.queue.lock() {
            q.play_next_insert_offset = 0;
        }
        if let Some(engine) = self.audio_engine.get() {
            engine.stop();
        }
        self.pending_resume_position_ms.store(0, Ordering::Release);
        let res = self.set_playback_status(PlaybackStatusDto::Stopped);
        self.persist_playback_snapshot(false);
        res
    }

    pub(crate) fn set_playback_status(&self, status: PlaybackStatusDto) -> Result<(), ApiError> {
        let event = {
            let mut state = self
                .playback
                .lock()
                .map_err(|_| ApiError::internal("playback mutex poisoned"))?;
            state.status = status;
            state.generation_id = self.current_generation();
            state.clone()
        };
        self.emit_playback(event);
        Ok(())
    }

    pub(crate) fn toggle_play_pause(&'static self) -> Result<PlaybackStatusDto, ApiError> {
        // Exact original behavior: no-op when queue has no loaded song!
        if !self.has_loaded_track() {
            return Ok(PlaybackStatusDto::Stopped);
        }
        let next = {
            let state = self
                .playback
                .lock()
                .map_err(|_| ApiError::internal("playback mutex poisoned"))?;
            match state.status {
                PlaybackStatusDto::Playing | PlaybackStatusDto::Buffering => {
                    PlaybackStatusDto::Paused
                }
                PlaybackStatusDto::Paused
                | PlaybackStatusDto::Stopped
                | PlaybackStatusDto::Ended => PlaybackStatusDto::Playing,
            }
        };
        match next {
            PlaybackStatusDto::Playing => self.play()?,
            _ => self.pause()?,
        }
        Ok(next)
    }

    pub(crate) fn set_play_mode(&'static self, mode: PlayModeDto) -> Result<(), ApiError> {
        let domain_mode = map_play_mode_to_domain(mode);
        {
            let mut q = self
                .queue
                .lock()
                .map_err(|_| ApiError::internal("queue mutex poisoned"))?;
            q.navigator.set_mode(domain_mode);
        }
        let event = {
            let mut state = self
                .playback
                .lock()
                .map_err(|_| ApiError::internal("playback mutex poisoned"))?;
            state.play_mode = mode;
            state.generation_id = self.current_generation();
            state.clone()
        };
        self.emit_playback(event);
        self.refresh_neighbor_previews();
        self.schedule_gapless_preload();
        self.persist_playback_snapshot(false);
        Ok(())
    }

    pub(crate) fn set_volume(&self, volume: f32) -> Result<(), ApiError> {
        if !volume.is_finite() {
            return Err(ApiError::invalid_argument("volume must be finite"));
        }
        let clamped = volume.clamp(0.0, 1.0);
        if let Some(engine) = self.audio_engine.get() {
            engine.set_volume(clamped);
        }
        let event = {
            let mut state = self
                .playback
                .lock()
                .map_err(|_| ApiError::internal("playback mutex poisoned"))?;
            state.volume = clamped;
            state.generation_id = self.current_generation();
            state.clone()
        };
        self.emit_playback(event);
        self.state_dirty.store(true, Ordering::Release);
        self.persist_playback_snapshot(false);
        Ok(())
    }

    pub(crate) fn seek_to(&self, position_ms: u64) -> Result<u64, ApiError> {
        let gen_id = self.bump_generation();
        let event = {
            let mut pos = self
                .position
                .lock()
                .map_err(|_| ApiError::internal("position mutex poisoned"))?;
            pos.generation_id = gen_id;
            pos.position_ms = if pos.duration_ms > 0 {
                position_ms.min(pos.duration_ms)
            } else {
                position_ms
            };
            *pos
        };
        if let Some(engine) = self.audio_engine.get() {
            engine.seek(event.position_ms, gen_id);
        } else {
            self.pending_resume_position_ms
                .store(event.position_ms, Ordering::Release);
        }
        self.emit_position(event);
        self.persist_playback_snapshot(false);
        Ok(gen_id)
    }

    pub(crate) fn get_shuffle_lock(&self) -> bool {
        self.shuffle_lock.load(Ordering::Acquire)
    }

    pub(crate) fn set_shuffle_lock_memory_only(&self, enabled: bool) {
        self.shuffle_lock.store(enabled, Ordering::Release);
    }

    pub(crate) fn set_shuffle_lock(&self, enabled: bool) -> Result<(), ApiError> {
        self.shuffle_lock.store(enabled, Ordering::Release);
        let encoded = if enabled { "true" } else { "false" };
        let _ = self.with_db(|conn| {
            library::set_kv(conn, SETTING_KEY_QUEUE_SHUFFLE_LOCK, encoded, now_unix_ms())
                .map_err(|e| ApiError::storage(e.to_string()))
        });
        self.emit_library_updated(vec![LibraryScopeDto::Settings]);
        Ok(())
    }

    pub(crate) fn shuffle_queue(&'static self) -> Result<u64, ApiError> {
        let len = self
            .queue
            .lock()
            .map_err(|_| ApiError::internal("queue mutex poisoned"))?
            .track_ids
            .len();
        if len == 0 {
            return Ok(self.current_generation());
        }

        let gen_id = self.bump_generation();
        let keep_first = self
            .audio_options
            .lock()
            .map(|o| o.shuffle_keep_current_first)
            .unwrap_or(false);
        let new_cur_index: usize = {
            let mut q = self
                .queue
                .lock()
                .map_err(|_| ApiError::internal("queue mutex poisoned"))?;
            q.play_next_insert_offset = 0;
            let len = q.track_ids.len();
            if len > 1 {
                let anchor = q.navigator.current_index().unwrap_or(0).min(len - 1);
                let playing_tid = q.track_ids[anchor];
                let before = (len >= 2).then(|| q.track_ids.clone());
                let QueueState {
                    track_ids,
                    navigator,
                    ..
                } = &mut *q;
                let target_cur = if keep_first {
                    navigator.shuffle_slice_anchoring_first(track_ids, anchor);
                    if anchor == 0 && before.as_deref() == Some(track_ids.as_slice()) && len >= 3 {
                        track_ids.swap(1, 2);
                    }
                    0
                } else {
                    navigator.shuffle_slice_all(track_ids);
                    if before.as_deref() == Some(track_ids.as_slice()) {
                        track_ids.swap(0, 1);
                    }
                    track_ids
                        .iter()
                        .position(|&id| id == playing_tid)
                        .unwrap_or(0)
                };
                navigator.set_queue(len, Some(target_cur));
                target_cur
            } else {
                q.navigator.set_queue(1, Some(0));
                0
            }
        };

        self.queue_dirty.store(true, Ordering::Release);
        let snapshot_event = self.build_queue_snapshot_event(gen_id)?;
        self.emit_queue(snapshot_event);

        // Refresh neighbor previews & queue_index WITHOUT interrupting active audio playback!
        let (prev_track, next_track) = self.resolve_neighbor_previews();
        let updated_np = if let Ok(mut np) = self.now_playing.lock() {
            np.generation_id = gen_id;
            if np.track.is_some() {
                np.queue_index = Some(new_cur_index as u32);
            }
            np.prev_track = prev_track;
            np.next_track = next_track;
            Some(np.clone())
        } else {
            None
        };
        if let Some(ev) = updated_np {
            self.emit_now_playing(ev);
        }

        self.schedule_gapless_preload();
        if len <= 5_000 {
            self.persist_playback_snapshot(true);
        } else {
            self.persist_playback_snapshot(false);
        }
        Ok(gen_id)
    }

    pub(crate) fn append_to_queue(&'static self, track_id: i64) -> Result<u64, ApiError> {
        let gen_id = self.bump_generation();
        let (was_empty, queue_len) = {
            let mut q = self
                .queue
                .lock()
                .map_err(|_| ApiError::internal("queue mutex poisoned"))?;
            if q.track_ids.is_empty() {
                q.track_ids.push(track_id);
                q.navigator.set_queue(1, Some(0));
                q.play_next_insert_offset = 0;
                (true, 1usize)
            } else {
                let insert_idx = q.track_ids.len();
                q.track_ids.push(track_id);
                q.navigator.on_item_inserted(insert_idx);
                (false, q.track_ids.len())
            }
        };

        self.queue_dirty.store(true, Ordering::Release);
        let snapshot_event = self.build_queue_snapshot_event(gen_id)?;
        self.emit_queue(snapshot_event);

        if was_empty {
            self.publish_now_playing_for_index(0, gen_id, 0)?;
        } else {
            self.refresh_neighbor_previews();
            self.schedule_gapless_preload();
        }
        if queue_len <= 5_000 {
            self.persist_playback_snapshot(true);
        } else {
            self.persist_playback_snapshot(false);
        }
        Ok(gen_id)
    }

    pub(crate) fn insert_play_next(&'static self, track_id: i64) -> Result<u64, ApiError> {
        let gen_id = self.bump_generation();
        let (was_empty, queue_len) = {
            let mut q = self
                .queue
                .lock()
                .map_err(|_| ApiError::internal("queue mutex poisoned"))?;
            if q.track_ids.is_empty() {
                q.track_ids.push(track_id);
                q.navigator.set_queue(1, Some(0));
                q.play_next_insert_offset = 0;
                (true, 1usize)
            } else {
                let cur = q.navigator.current_index().unwrap_or(0);
                let insert_idx = (cur + 1 + q.play_next_insert_offset).min(q.track_ids.len());
                q.track_ids.insert(insert_idx, track_id);
                q.navigator.on_item_inserted(insert_idx);
                q.play_next_insert_offset += 1;
                (false, q.track_ids.len())
            }
        };

        self.queue_dirty.store(true, Ordering::Release);
        let snapshot_event = self.build_queue_snapshot_event(gen_id)?;
        self.emit_queue(snapshot_event);

        if was_empty {
            self.publish_now_playing_for_index(0, gen_id, 0)?;
        } else {
            self.refresh_neighbor_previews();
            self.schedule_gapless_preload();
        }
        if queue_len <= 5_000 {
            self.persist_playback_snapshot(true);
        } else {
            self.persist_playback_snapshot(false);
        }
        Ok(gen_id)
    }

    pub(crate) fn set_queue_and_play(
        &'static self,
        mut track_ids: Vec<i64>,
        start_index: u32,
    ) -> Result<u64, ApiError> {
        if !track_ids.is_empty() && start_index as usize >= track_ids.len() {
            return Err(ApiError::invalid_argument(format!(
                "start_index {start_index} out of bounds for queue length {}",
                track_ids.len()
            )));
        }

        self.cancel_waiting_sleep_timer_on_track_switch();
        let gen_id = self.bump_generation();
        let mut selected_idx = if track_ids.is_empty() {
            None
        } else {
            Some(start_index as usize)
        };
        let queue_len = track_ids.len();

        {
            let mut q = self
                .queue
                .lock()
                .map_err(|_| ApiError::internal("queue mutex poisoned"))?;
            q.play_next_insert_offset = 0;
            if !track_ids.is_empty() && self.shuffle_lock.load(Ordering::Acquire) {
                let keep_first = self
                    .audio_options
                    .lock()
                    .map(|o| o.shuffle_keep_current_first)
                    .unwrap_or(false);
                if keep_first {
                    q.navigator
                        .shuffle_slice_anchoring_first(&mut track_ids, start_index as usize);
                    selected_idx = Some(0);
                } else {
                    let chosen_tid = track_ids[start_index as usize];
                    q.navigator.shuffle_slice_all(&mut track_ids);
                    selected_idx = track_ids
                        .iter()
                        .position(|&id| id == chosen_tid)
                        .or(Some(0));
                }
            }
            q.navigator.set_queue(track_ids.len(), selected_idx);
            q.track_ids = track_ids;
        }
        self.pending_resume_position_ms.store(0, Ordering::Release);
        self.queue_dirty.store(true, Ordering::Release);
        let snapshot_event = self.build_queue_snapshot_event(gen_id)?;
        self.emit_queue(snapshot_event);

        if let Some(idx) = selected_idx {
            self.load_queue_index_into_engine(idx, gen_id)?;
        } else {
            self.stop()?;
        }

        // Persist immediately for <=5000 queues (sub-5ms in SQLite WAL); huge queues flush cleanly on next 10s snapshot
        if queue_len <= 5_000 {
            self.persist_playback_snapshot(true);
        } else {
            self.persist_playback_snapshot(false);
        }

        Ok(gen_id)
    }

    pub(crate) fn set_queue_from_filter(
        &'static self,
        filter: TrackFilterDto,
        start_track_id: i64,
    ) -> Result<u64, ApiError> {
        let domain_filter = map_filter(filter);
        let track_ids = self.with_db(|conn| {
            library::query_track_ids(conn, &domain_filter)
                .map_err(|e| ApiError::storage(e.to_string()))
        })?;
        if track_ids.is_empty() {
            return self.set_queue_and_play(Vec::new(), 0);
        }
        let start_idx = track_ids
            .iter()
            .position(|&id| id == start_track_id)
            .unwrap_or(0) as u32;
        self.set_queue_and_play(track_ids, start_idx)
    }

    pub(crate) fn query_queue_page(
        &self,
        offset: u32,
        limit: u32,
    ) -> Result<QueuePageDto, ApiError> {
        let safe_limit = if limit == 0 { 100 } else { limit.min(500) } as usize;
        let (slice_ids, total_count, current_index) = {
            let q = self
                .queue
                .lock()
                .map_err(|_| ApiError::internal("queue mutex poisoned"))?;
            let total = q.track_ids.len();
            let start = (offset as usize).min(total);
            let end = start.saturating_add(safe_limit).min(total);
            (
                q.track_ids[start..end].to_vec(),
                total as u32,
                q.navigator.current_index().map(|i| i as u32),
            )
        };
        let items = self.resolve_queue_items(&slice_ids);
        Ok(QueuePageDto {
            items,
            total_count,
            offset,
            current_index,
            generation_id: self.current_generation(),
        })
    }

    pub(crate) fn play_queue_index(&'static self, index: u32) -> Result<u64, ApiError> {
        self.cancel_waiting_sleep_timer_on_track_switch();
        let gen_id = self.bump_generation();
        {
            let mut q = self
                .queue
                .lock()
                .map_err(|_| ApiError::internal("queue mutex poisoned"))?;
            if q.navigator.select_index(index as usize).is_none() {
                return Err(ApiError::new(
                    ApiErrorCode::NotFound,
                    format!(
                        "queue index {index} out of range (len={})",
                        q.track_ids.len()
                    ),
                ));
            }
            q.play_next_insert_offset = 0;
        }
        self.load_queue_index_into_engine(index as usize, gen_id)?;
        Ok(gen_id)
    }

    pub(crate) fn navigate_next(&'static self, manual: bool) -> Result<u64, ApiError> {
        if manual {
            self.cancel_waiting_sleep_timer_on_track_switch();
        }
        let gen_id = self.bump_generation();
        let outcome = {
            let mut q = self
                .queue
                .lock()
                .map_err(|_| ApiError::internal("queue mutex poisoned"))?;
            let out = q.navigator.next(manual);
            if matches!(
                out,
                NavigationOutcome::Select { .. } | NavigationOutcome::StopPlayback { .. }
            ) {
                q.play_next_insert_offset = 0;
            }
            out
        };

        match outcome {
            NavigationOutcome::Select { queue_index, toast } => {
                if let Some(t) = toast {
                    self.emit_toast(map_toast_code(t), None);
                }
                self.load_queue_index_into_engine(queue_index, gen_id)?;
            }
            NavigationOutcome::StopPlayback { toast } => {
                if let Some(t) = toast {
                    self.emit_toast(map_toast_code(t), None);
                }
                self.stop()?;
            }
            NavigationOutcome::Empty => {}
        }
        Ok(gen_id)
    }

    pub(crate) fn navigate_prev(&'static self) -> Result<u64, ApiError> {
        self.cancel_waiting_sleep_timer_on_track_switch();
        let gen_id = self.bump_generation();
        let outcome = {
            let mut q = self
                .queue
                .lock()
                .map_err(|_| ApiError::internal("queue mutex poisoned"))?;
            let out = q.navigator.prev();
            if matches!(out, NavigationOutcome::Select { .. }) {
                q.play_next_insert_offset = 0;
            }
            out
        };

        if let NavigationOutcome::Select { queue_index, toast } = outcome {
            if let Some(t) = toast {
                self.emit_toast(map_toast_code(t), None);
            }
            self.load_queue_index_into_engine(queue_index, gen_id)?;
        }
        Ok(gen_id)
    }

    fn resolve_track_path(&self, track_id: i64) -> Option<PathBuf> {
        self.with_db(|conn| {
            library::get_track_path(conn, track_id).map_err(|e| ApiError::storage(e.to_string()))
        })
        .ok()
        .flatten()
        .map(PathBuf::from)
    }

    fn load_queue_index_into_engine(
        &'static self,
        idx: usize,
        gen_id: u64,
    ) -> Result<(), ApiError> {
        self.pending_resume_position_ms.store(0, Ordering::Release);
        self.load_queue_index_into_engine_at(idx, gen_id, 0)
    }

    fn load_queue_index_into_engine_at(
        &'static self,
        idx: usize,
        gen_id: u64,
        start_position_ms: u64,
    ) -> Result<(), ApiError> {
        let track_id = {
            let q = self
                .queue
                .lock()
                .map_err(|_| ApiError::internal("queue mutex poisoned"))?;
            q.track_ids.get(idx).copied()
        };
        let file_path = track_id.and_then(|tid| self.resolve_track_path(tid));

        self.publish_now_playing_for_index(idx, gen_id, start_position_ms)?;

        if let Some(path) = file_path {
            if path.is_file() {
                let engine = self.ensure_audio_engine();
                if let Ok(pb) = self.playback.lock() {
                    engine.set_volume(pb.volume);
                }
                engine.load_and_play(&path, gen_id, start_position_ms);
                self.schedule_gapless_preload();
                self.set_playback_status(PlaybackStatusDto::Playing)?;
            } else {
                // Real DB track whose file is missing/unreadable: fail honestly through the
                // circuit breaker instead of faking a silent Playing state at 0:00!
                self.handle_audio_engine_event(AudioEngineEvent::TrackError {
                    generation_id: gen_id,
                    message: format!("音频文件不存在或不可读: {}", path.display()),
                });
            }
        } else {
            self.set_playback_status(PlaybackStatusDto::Playing)?;
        }
        self.persist_playback_snapshot(false);
        Ok(())
    }

    fn resolve_neighbor_previews(
        &self,
    ) -> (Option<MiniTrackPreviewDto>, Option<MiniTrackPreviewDto>) {
        let (prev_id, next_id) = match self.queue.lock() {
            Ok(q) => {
                if q.track_ids.len() <= 1 {
                    (None, None)
                } else {
                    let p = q
                        .navigator
                        .peek_prev()
                        .and_then(|i| q.track_ids.get(i).copied());
                    let n = q
                        .navigator
                        .peek_manual_next()
                        .and_then(|i| q.track_ids.get(i).copied());
                    (p, n)
                }
            }
            Err(_) => (None, None),
        };

        let fetch = |tid: Option<i64>| -> Option<MiniTrackPreviewDto> {
            let id = tid?;
            self.with_db(|conn| {
                library::get_mini_track_preview(conn, id)
                    .map_err(|e| ApiError::storage(e.to_string()))
            })
            .ok()
            .flatten()
            .map(map_mini_preview)
        };

        (fetch(prev_id), fetch(next_id))
    }

    fn refresh_neighbor_previews(&self) {
        let (prev_track, next_track) = self.resolve_neighbor_previews();
        let updated = if let Ok(mut np) = self.now_playing.lock() {
            if np.track.is_none() {
                None
            } else {
                np.prev_track = prev_track;
                np.next_track = next_track;
                Some(np.clone())
            }
        } else {
            None
        };
        if let Some(ev) = updated {
            self.emit_now_playing(ev);
        }
    }

    fn publish_now_playing_for_index(
        &self,
        idx: usize,
        gen_id: u64,
        initial_position_ms: u64,
    ) -> Result<(), ApiError> {
        let track_id = {
            let q = self
                .queue
                .lock()
                .map_err(|_| ApiError::internal("queue mutex poisoned"))?;
            q.track_ids.get(idx).copied()
        };

        let (track_detail, palette) = if let Some(tid) = track_id {
            self.with_db(|conn| {
                let detail = library::get_track_detail(conn, tid)
                    .map_err(|e| ApiError::storage(e.to_string()))?;
                let pal = if let Some(hash) = detail.as_ref().and_then(|d| d.cover_hash.as_deref())
                {
                    if let Some(mut rec) = library::get_cover(conn, hash)
                        .map_err(|e| ApiError::storage(e.to_string()))?
                    {
                        // W40 #14: Lazily backfill pre-W36 cached covers with WCAG regional contrast stats
                        if rec.luma_std <= 0.0 && std::path::Path::new(&rec.medium_path).is_file() {
                            if let Ok(fresh) = windchime_bridge::visual::analyze_cover_file(
                                std::path::Path::new(&rec.medium_path),
                            ) {
                                rec.avg_light = fresh.avg_luma;
                                rec.is_light = fresh.is_light;
                                rec.is_high_contrast = fresh.is_high_contrast;
                                rec.luma_std = fresh.luma_std;
                                rec.top_luma = fresh.top_luma;
                                rec.bottom_luma = fresh.bottom_luma;
                                rec.primary_color_argb = fresh.primary_color.to_argb_u32(0xFF);
                                rec.dominant_colors_argb = [
                                    fresh.dominant_colors[0].to_argb_u32(0xFF),
                                    fresh.dominant_colors[1].to_argb_u32(0xFF),
                                    fresh.dominant_colors[2].to_argb_u32(0xFF),
                                ];
                                let _ = library::upsert_cover(conn, &rec);
                            }
                        }
                        Some(map_cover_palette(rec))
                    } else {
                        None
                    }
                } else {
                    None
                };
                Ok((detail.map(map_track_detail), pal))
            })
            .unwrap_or((None, None))
        } else {
            (None, None)
        };

        let (prev_track, next_track) = self.resolve_neighbor_previews();
        let is_fav = track_detail.as_ref().is_some_and(|t| t.is_favorite);
        let duration_ms = track_detail.as_ref().map_or(0, |t| t.duration_ms);
        let clamped_pos = if duration_ms > 0 {
            initial_position_ms.min(duration_ms)
        } else {
            initial_position_ms
        };

        let np_event = NowPlayingEvent {
            generation_id: gen_id,
            queue_index: Some(idx as u32),
            track: track_detail,
            cover_palette: palette,
            prev_track,
            next_track,
        };
        if let Ok(mut np) = self.now_playing.lock() {
            *np = np_event.clone();
        }
        self.emit_now_playing(np_event);

        if let Ok(mut pb) = self.playback.lock() {
            pb.is_favorite = is_fav;
            pb.generation_id = gen_id;
            self.emit_playback(pb.clone());
        }

        if let Ok(mut pos) = self.position.lock() {
            pos.generation_id = gen_id;
            pos.position_ms = clamped_pos;
            pos.duration_ms = duration_ms;
            self.emit_position(*pos);
        }

        Ok(())
    }

    fn schedule_gapless_preload(&'static self) {
        let Some(engine) = self.audio_engine.get() else {
            return;
        };
        let gapless_enabled = self
            .audio_options
            .lock()
            .map(|o| o.gapless_enabled)
            .unwrap_or(true);
        if !gapless_enabled {
            engine.preload_next(None, 0);
            return;
        }
        let suppress_gapless = self.sleep_waiting_track_end.load(Ordering::Acquire)
            || self
                .sleep_timer
                .lock()
                .ok()
                .is_some_and(|t| t.active && t.stop_after_current && t.remaining_sec <= 5);
        if suppress_gapless {
            engine.preload_next(None, 0);
            return;
        }
        let next_tid = self.queue.lock().ok().and_then(|q| {
            let next_idx = q.navigator.peek_auto_next()?;
            q.track_ids.get(next_idx).copied()
        });
        let next_path = next_tid.and_then(|tid| self.resolve_track_path(tid));
        // Pass `0` so `advance_cursor_after_gapless()` owns bumping `self.generation` at the
        // exact moment of transition — immune to intermediate seeks/reorders!
        engine.preload_next(next_path.filter(|p| p.is_file()), 0);
    }

    /// Removes every occurrence of `track_id` from the active queue from highest index down
    /// so active playback handles are released cleanly before deleting files on disk.
    pub(crate) fn remove_track_id_from_queue(&'static self, track_id: i64) -> Result<(), ApiError> {
        let matching_indices: Vec<u32> = {
            let q = self
                .queue
                .lock()
                .map_err(|_| ApiError::internal("queue mutex poisoned"))?;
            q.track_ids
                .iter()
                .enumerate()
                .filter_map(|(i, &tid)| (tid == track_id).then_some(i as u32))
                .rev()
                .collect()
        };
        for idx in matching_indices {
            self.remove_queue_item(idx)?;
        }
        Ok(())
    }

    pub(crate) fn remove_queue_item(&'static self, index: u32) -> Result<(), ApiError> {
        let gen_id = self.bump_generation();
        let (event, was_current, next_index) = {
            let mut q = self
                .queue
                .lock()
                .map_err(|_| ApiError::internal("queue mutex poisoned"))?;
            if index as usize >= q.track_ids.len() {
                return Err(ApiError::not_found(format!(
                    "queue index {index} out of range"
                )));
            }
            let old_cur = q.navigator.current_index();
            let was_current = old_cur == Some(index as usize);
            if was_current {
                q.play_next_insert_offset = 0;
            } else if let Some(cur) = old_cur {
                let removed = index as usize;
                if removed > cur && removed <= cur + q.play_next_insert_offset {
                    q.play_next_insert_offset = q.play_next_insert_offset.saturating_sub(1);
                }
            }
            q.track_ids.remove(index as usize);
            q.navigator.on_item_removed(index as usize);
            let next_idx = q.navigator.current_index();
            let ev = QueueEvent::Removed {
                index,
                current_index: next_idx.map(|i| i as u32),
                generation_id: gen_id,
            };
            (ev, was_current, next_idx)
        };
        self.emit_queue(event);
        self.queue_dirty.store(true, Ordering::Release);

        // Exact HarmonyOS ArkTS `class_audio_player.ets:746-757` & Android `AudioPlayer.kt:428-438`:
        // Removing the currently playing track immediately auto-plays the next track (or new tail
        // if last item was removed); removing the final track in the queue stops & clears NowPlaying.
        if was_current {
            self.cancel_waiting_sleep_timer_on_track_switch();
            if let Some(next_idx) = next_index {
                self.load_queue_index_into_engine(next_idx, gen_id)?;
            } else {
                self.stop()?;
                let empty_np = NowPlayingEvent {
                    generation_id: gen_id,
                    queue_index: None,
                    track: None,
                    cover_palette: None,
                    prev_track: None,
                    next_track: None,
                };
                if let Ok(mut np) = self.now_playing.lock() {
                    *np = empty_np.clone();
                }
                self.emit_now_playing(empty_np);
                if let Ok(mut pos) = self.position.lock() {
                    pos.generation_id = gen_id;
                    pos.position_ms = 0;
                    pos.duration_ms = 0;
                    self.emit_position(*pos);
                }
            }
        } else {
            self.refresh_neighbor_previews();
            self.schedule_gapless_preload();
        }
        self.persist_playback_snapshot(true);
        Ok(())
    }

    pub(crate) fn reorder_queue_item(
        &'static self,
        from_index: u32,
        to_index: u32,
    ) -> Result<(), ApiError> {
        let gen_id = self.bump_generation();
        let event = {
            let mut q = self
                .queue
                .lock()
                .map_err(|_| ApiError::internal("queue mutex poisoned"))?;
            let len = q.track_ids.len();
            if from_index as usize >= len || to_index as usize >= len {
                return Err(ApiError::invalid_argument(format!(
                    "reorder indices ({from_index} -> {to_index}) out of bounds for queue len {len}"
                )));
            }
            let tid = q.track_ids.remove(from_index as usize);
            q.track_ids.insert(to_index as usize, tid);
            q.navigator
                .on_item_reordered(from_index as usize, to_index as usize);
            QueueEvent::Reordered {
                from_index,
                to_index,
                current_index: q.navigator.current_index().map(|i| i as u32),
                generation_id: gen_id,
            }
        };
        self.emit_queue(event);
        self.queue_dirty.store(true, Ordering::Release);
        self.refresh_neighbor_previews();
        self.schedule_gapless_preload();
        self.persist_playback_snapshot(false);
        Ok(())
    }

    /// Rule: Once the sleep timer countdown has reached 0 and we are waiting for the
    /// current final track to finish (`sleep_waiting_track_end == true`), manually
    /// switching tracks or stopping playback cancels the expired sleep timer.
    fn cancel_waiting_sleep_timer_on_track_switch(&'static self) {
        if self.sleep_waiting_track_end.load(Ordering::Acquire) {
            let _ = self.cancel_sleep_timer();
        }
    }

    /// Updates the persisted "stop after current track" preference and applies it live
    /// to any currently active sleep timer (including immediate pause if already waiting
    /// for the final song to finish when switched OFF).
    pub(crate) fn set_sleep_stop_after_current_pref(
        &'static self,
        enabled: bool,
    ) -> Result<(), ApiError> {
        self.sleep_stop_after_current_pref
            .store(enabled, Ordering::Release);
        let (event, pause_now, refresh_preload) = {
            let mut timer = self
                .sleep_timer
                .lock()
                .map_err(|_| ApiError::internal("sleep_timer mutex poisoned"))?;
            timer.stop_after_current = enabled;
            if !enabled
                && ((timer.active && timer.remaining_sec == 0)
                    || self.sleep_waiting_track_end.load(Ordering::Acquire))
            {
                timer.active = false;
                timer.remaining_sec = 0;
                self.sleep_waiting_track_end.store(false, Ordering::Release);
                (*timer, true, false)
            } else {
                (*timer, false, timer.active)
            }
        };
        self.emit_sleep_timer(event);
        if pause_now {
            let _ = self.pause();
            self.emit_toast(ToastCodeDto::SleepTimerPaused, None);
        } else if refresh_preload {
            self.schedule_gapless_preload();
        }
        Ok(())
    }

    pub(crate) fn set_sleep_timer(
        &'static self,
        duration_sec: u32,
        stop_after_current: bool,
    ) -> Result<(), ApiError> {
        if duration_sec == 0 {
            return Err(ApiError::invalid_argument(
                "sleep timer duration_sec must be greater than 0",
            ));
        }
        self.ensure_ticker_started();
        self.sleep_stop_after_current_pref
            .store(stop_after_current, Ordering::Release);
        let encoded_pref = if stop_after_current { "true" } else { "false" };
        let _ = self.with_db(|conn| {
            library::set_kv(
                conn,
                SETTING_KEY_SLEEP_STOP_AFTER_CURRENT,
                encoded_pref,
                now_unix_ms(),
            )
            .map_err(|e| ApiError::storage(e.to_string()))
        });
        self.sleep_waiting_track_end.store(false, Ordering::Release);
        let event = {
            let mut timer = self
                .sleep_timer
                .lock()
                .map_err(|_| ApiError::internal("sleep_timer mutex poisoned"))?;
            timer.active = true;
            timer.remaining_sec = duration_sec;
            timer.stop_after_current = stop_after_current;
            *timer
        };
        self.emit_sleep_timer(event);
        self.schedule_gapless_preload();
        Ok(())
    }

    pub(crate) fn cancel_sleep_timer(&'static self) -> Result<(), ApiError> {
        self.sleep_waiting_track_end.store(false, Ordering::Release);
        let persisted_pref = self.sleep_stop_after_current_pref.load(Ordering::Acquire);
        let event = {
            let mut timer = self
                .sleep_timer
                .lock()
                .map_err(|_| ApiError::internal("sleep_timer mutex poisoned"))?;
            timer.active = false;
            timer.remaining_sec = 0;
            timer.stop_after_current = persisted_pref;
            *timer
        };
        self.emit_sleep_timer(event);
        self.schedule_gapless_preload();
        Ok(())
    }

    pub(crate) fn set_backend_preference(
        &self,
        pref: AudioBackendPreferenceDto,
    ) -> Result<(), ApiError> {
        let normalized = if !audio::is_aaudio_supported_on_device() {
            AudioBackendPreferenceDto::OpenSlEs
        } else {
            match pref {
                AudioBackendPreferenceDto::OpenSlEs => AudioBackendPreferenceDto::OpenSlEs,
                _ => AudioBackendPreferenceDto::AAudio,
            }
        };
        *self
            .backend_pref
            .lock()
            .map_err(|_| ApiError::internal("backend_pref mutex poisoned"))? = normalized;
        if let Some(engine) = self.audio_engine.get() {
            engine.switch_backend(map_pref_to_backend_kind(normalized));
        }
        Ok(())
    }

    pub(crate) fn get_audio_dsp_options(&self) -> Result<AudioAdvancedOptionsDto, ApiError> {
        self.audio_options
            .lock()
            .map(|g| *g)
            .map_err(|_| ApiError::internal("audio_options mutex poisoned"))
    }

    pub(crate) fn set_audio_dsp_options(
        &'static self,
        mut options: AudioAdvancedOptionsDto,
    ) -> Result<(), ApiError> {
        options.fade_duration_ms = options.fade_duration_ms.clamp(5, 1_000);
        options.custom_buffer_ms = options.custom_buffer_ms.clamp(20, 500);
        *self
            .audio_options
            .lock()
            .map_err(|_| ApiError::internal("audio_options mutex poisoned"))? = options;

        let ts = now_unix_ms();
        let _ = self.with_db(|conn| {
            library::set_kv(
                conn,
                "audio.gapless_enabled",
                if options.gapless_enabled {
                    "true"
                } else {
                    "false"
                },
                ts,
            )
            .map_err(|e| ApiError::storage(e.to_string()))?;
            library::set_kv(
                conn,
                "audio.fade_enabled",
                if options.fade_enabled {
                    "true"
                } else {
                    "false"
                },
                ts,
            )
            .map_err(|e| ApiError::storage(e.to_string()))?;
            library::set_kv(
                conn,
                "audio.fade_duration_ms",
                &options.fade_duration_ms.to_string(),
                ts,
            )
            .map_err(|e| ApiError::storage(e.to_string()))?;
            library::set_kv(
                conn,
                "audio.buffer_preset",
                buffer_preset_to_str(options.buffer_preset),
                ts,
            )
            .map_err(|e| ApiError::storage(e.to_string()))?;
            library::set_kv(
                conn,
                "audio.custom_buffer_ms",
                &options.custom_buffer_ms.to_string(),
                ts,
            )
            .map_err(|e| ApiError::storage(e.to_string()))?;
            library::set_kv(
                conn,
                "audio.src_mode",
                src_mode_to_str(options.src_mode),
                ts,
            )
            .map_err(|e| ApiError::storage(e.to_string()))?;
            library::set_kv(
                conn,
                "audio.shuffle_keep_current_first",
                if options.shuffle_keep_current_first {
                    "true"
                } else {
                    "false"
                },
                ts,
            )
            .map_err(|e| ApiError::storage(e.to_string()))?;
            Ok(())
        });

        if let Some(engine) = self.audio_engine.get() {
            engine.set_audio_options(
                options.fade_enabled,
                options.fade_duration_ms,
                map_buffer_preset_to_domain(options.buffer_preset),
                options.custom_buffer_ms,
                map_src_mode_to_domain(options.src_mode),
            );
        }
        self.schedule_gapless_preload();
        self.emit_library_updated(vec![LibraryScopeDto::Settings]);
        Ok(())
    }

    pub(crate) fn audio_diagnostics(&self) -> Result<AudioDiagnosticsDto, ApiError> {
        let preferred_backend = *self
            .backend_pref
            .lock()
            .map_err(|_| ApiError::internal("backend_pref mutex poisoned"))?;
        let opts = *self
            .audio_options
            .lock()
            .map_err(|_| ApiError::internal("audio_options mutex poisoned"))?;

        if let Some(engine) = self.audio_engine.get() {
            let snap = engine.snapshot();
            return Ok(AudioDiagnosticsDto {
                active_backend: map_backend_kind(snap.backend),
                preferred_backend,
                source_sample_rate_hz: (snap.source_sample_rate_hz > 0)
                    .then_some(snap.source_sample_rate_hz),
                actual_output_sample_rate_hz: (snap.output_sample_rate_hz > 0)
                    .then_some(snap.output_sample_rate_hz),
                resampling_active: snap.resampling_active,
                gapless_enabled: opts.gapless_enabled,
                fade_enabled: opts.fade_enabled,
                fade_duration_ms: opts.fade_duration_ms,
                buffer_preset: opts.buffer_preset,
                custom_buffer_ms: opts.custom_buffer_ms,
                src_mode: opts.src_mode,
                shuffle_keep_current_first: opts.shuffle_keep_current_first,
                xrun_count: snap.xrun_count,
            });
        }

        #[cfg(target_os = "android")]
        let active_backend = if !audio::is_aaudio_supported_on_device() {
            AudioBackendKindDto::OpenSlEs
        } else {
            match preferred_backend {
                AudioBackendPreferenceDto::OpenSlEs => AudioBackendKindDto::OpenSlEs,
                AudioBackendPreferenceDto::AudioTrack => AudioBackendKindDto::AudioTrack,
                AudioBackendPreferenceDto::Auto | AudioBackendPreferenceDto::AAudio => {
                    AudioBackendKindDto::AAudio
                }
            }
        };
        #[cfg(not(target_os = "android"))]
        let active_backend = AudioBackendKindDto::CpalDesktop;

        Ok(AudioDiagnosticsDto {
            active_backend,
            preferred_backend,
            source_sample_rate_hz: None,
            actual_output_sample_rate_hz: None,
            resampling_active: false,
            gapless_enabled: opts.gapless_enabled,
            fade_enabled: opts.fade_enabled,
            fade_duration_ms: opts.fade_duration_ms,
            buffer_preset: opts.buffer_preset,
            custom_buffer_ms: opts.custom_buffer_ms,
            src_mode: opts.src_mode,
            shuffle_keep_current_first: opts.shuffle_keep_current_first,
            xrun_count: 0,
        })
    }
}

fn default_audio_options() -> AudioAdvancedOptionsDto {
    AudioAdvancedOptionsDto {
        gapless_enabled: true,
        fade_enabled: false,
        fade_duration_ms: 250,
        buffer_preset: AudioBufferPresetDto::Balanced,
        custom_buffer_ms: 80,
        src_mode: AudioSrcModeDto::Disabled,
        shuffle_keep_current_first: false,
    }
}

fn buffer_preset_to_str(preset: AudioBufferPresetDto) -> &'static str {
    match preset {
        AudioBufferPresetDto::LowLatency => "low_latency",
        AudioBufferPresetDto::Balanced => "balanced",
        AudioBufferPresetDto::Stable => "stable",
        AudioBufferPresetDto::Custom => "custom",
    }
}

fn parse_buffer_preset(raw: &str) -> AudioBufferPresetDto {
    match raw.trim().to_ascii_lowercase().as_str() {
        "low_latency" => AudioBufferPresetDto::LowLatency,
        "stable" => AudioBufferPresetDto::Stable,
        "custom" => AudioBufferPresetDto::Custom,
        _ => AudioBufferPresetDto::Balanced,
    }
}

fn map_buffer_preset_to_domain(preset: AudioBufferPresetDto) -> AudioBufferPreset {
    match preset {
        AudioBufferPresetDto::LowLatency => AudioBufferPreset::LowLatency,
        AudioBufferPresetDto::Balanced => AudioBufferPreset::Balanced,
        AudioBufferPresetDto::Stable => AudioBufferPreset::Stable,
        AudioBufferPresetDto::Custom => AudioBufferPreset::Custom,
    }
}

fn src_mode_to_str(mode: AudioSrcModeDto) -> &'static str {
    match mode {
        AudioSrcModeDto::Disabled => "disabled",
        AudioSrcModeDto::Fixed44k1 => "fixed_44k1",
        AudioSrcModeDto::Fixed48k => "fixed_48k",
        AudioSrcModeDto::Fixed96k => "fixed_96k",
        AudioSrcModeDto::Fixed192k => "fixed_192k",
    }
}

fn parse_src_mode(raw: &str) -> AudioSrcModeDto {
    match raw.trim().to_ascii_lowercase().as_str() {
        "fixed_44k1" => AudioSrcModeDto::Fixed44k1,
        "fixed_48k" => AudioSrcModeDto::Fixed48k,
        "fixed_96k" => AudioSrcModeDto::Fixed96k,
        "fixed_192k" => AudioSrcModeDto::Fixed192k,
        _ => AudioSrcModeDto::Disabled,
    }
}

fn map_src_mode_to_domain(mode: AudioSrcModeDto) -> AudioSrcMode {
    match mode {
        AudioSrcModeDto::Disabled => AudioSrcMode::Disabled,
        AudioSrcModeDto::Fixed44k1 => AudioSrcMode::Fixed44k1,
        AudioSrcModeDto::Fixed48k => AudioSrcMode::Fixed48k,
        AudioSrcModeDto::Fixed96k => AudioSrcMode::Fixed96k,
        AudioSrcModeDto::Fixed192k => AudioSrcMode::Fixed192k,
    }
}

/// 200ms position pusher (playing-only), 1Hz sleep timer countdown (active-only),
/// and 10-second crash-safe playback state + queue snapshot persistence (`50 × 200ms = 10s`).
fn run_ticker_loop() {
    let mut sub_tick: u8 = 0;
    let mut snapshot_tick: u8 = 0;
    loop {
        std::thread::sleep(Duration::from_millis(200));
        let rt = runtime();
        let mut is_actively_playing = false;

        // 1. Position stream: push ONLY while playing (zero idle traffic when paused),
        //    and NEVER emit while an async Seek/LoadAndPlay is still in flight on the decode
        //    thread (prevents pre-seek position from getting stamped with the new generation_id!).
        if let Some(engine) = rt.audio_engine.get() {
            let snap = engine.snapshot();
            if snap.is_playing {
                is_actively_playing = true;
                if !snap.position_pending {
                    let ev = if let Ok(mut pos) = rt.position.lock() {
                        let dur = if snap.duration_ms > 0 {
                            snap.duration_ms
                        } else {
                            pos.duration_ms
                        };
                        let clamped_pos = if dur > 0 {
                            snap.position_ms.min(dur)
                        } else {
                            snap.position_ms
                        };
                        let next = PositionEvent {
                            generation_id: rt.current_generation(),
                            position_ms: clamped_pos,
                            duration_ms: dur,
                        };
                        *pos = next;
                        Some(next)
                    } else {
                        None
                    };
                    if let Some(ev) = ev {
                        rt.emit_position(ev);
                    }
                }
            }
        }

        // 2. Sleep timer: 1Hz tick (every 5 × 200ms), ONLY when active
        sub_tick = (sub_tick + 1) % 5;
        if sub_tick == 0 {
            enum SleepTickAction {
                Emit(SleepTimerEvent),
                EnterWaitTrackEnd(SleepTimerEvent),
                PauseNow(SleepTimerEvent),
            }

            let is_playing_now = rt.playback.lock().ok().is_some_and(|p| {
                matches!(
                    p.status,
                    PlaybackStatusDto::Playing | PlaybackStatusDto::Buffering
                )
            }) && rt.has_loaded_track();

            let action = rt.sleep_timer.lock().ok().and_then(|mut timer| {
                if !timer.active || timer.remaining_sec == 0 {
                    // Inactive OR already waiting for the final song to finish (never spam 1Hz).
                    return None;
                }
                if timer.remaining_sec > 1 {
                    timer.remaining_sec -= 1;
                    Some(SleepTickAction::Emit(*timer))
                } else {
                    timer.remaining_sec = 0;
                    if timer.stop_after_current && is_playing_now {
                        Some(SleepTickAction::EnterWaitTrackEnd(*timer))
                    } else {
                        timer.active = false;
                        Some(SleepTickAction::PauseNow(*timer))
                    }
                }
            });

            match action {
                Some(SleepTickAction::Emit(event)) => {
                    rt.emit_sleep_timer(event);
                    if event.stop_after_current && event.remaining_sec <= 5 {
                        if let Some(engine) = rt.audio_engine.get() {
                            engine.preload_next(None, 0);
                        }
                    }
                }
                Some(SleepTickAction::EnterWaitTrackEnd(event)) => {
                    rt.sleep_waiting_track_end.store(true, Ordering::Release);
                    if let Some(engine) = rt.audio_engine.get() {
                        engine.preload_next(None, 0);
                    }
                    rt.emit_sleep_timer(event);
                    rt.emit_toast(ToastCodeDto::SleepTimerStopAfterCurrent, None);
                }
                Some(SleepTickAction::PauseNow(event)) => {
                    rt.sleep_waiting_track_end.store(false, Ordering::Release);
                    rt.emit_sleep_timer(event);
                    let _ = rt.pause();
                    rt.emit_toast(ToastCodeDto::SleepTimerPaused, None);
                }
                None => {}
            }
        }

        // 3. Crash-safe 10-second periodic snapshot (`50 × 200ms = 10s`)
        snapshot_tick = (snapshot_tick + 1) % 50;
        if snapshot_tick == 0
            && (is_actively_playing
                || rt.queue_dirty.load(Ordering::Acquire)
                || rt.state_dirty.load(Ordering::Acquire))
        {
            rt.persist_playback_snapshot(false);
        }
    }
}

fn map_play_mode_to_domain(mode: PlayModeDto) -> PlayMode {
    match mode {
        PlayModeDto::Sequential => PlayMode::Sequential,
        PlayModeDto::ListLoop => PlayMode::ListLoop,
        PlayModeDto::SingleLoop => PlayMode::SingleLoop,
        PlayModeDto::Shuffle => PlayMode::Shuffle,
    }
}

fn play_mode_to_str(mode: PlayModeDto) -> &'static str {
    match mode {
        PlayModeDto::Sequential => "sequential",
        PlayModeDto::ListLoop => "list_loop",
        PlayModeDto::SingleLoop => "single_loop",
        PlayModeDto::Shuffle => "shuffle",
    }
}

fn parse_play_mode(raw: &str) -> PlayModeDto {
    match raw.trim().to_ascii_lowercase().as_str() {
        "sequential" => PlayModeDto::Sequential,
        "single_loop" => PlayModeDto::SingleLoop,
        "shuffle" => PlayModeDto::Shuffle,
        _ => PlayModeDto::ListLoop,
    }
}

fn map_mini_preview(row: MiniTrackPreviewRow) -> MiniTrackPreviewDto {
    MiniTrackPreviewDto {
        track_id: row.track_id,
        file_name: row.file_name,
        title: row.title,
        thumb_cover_path: row.thumb_cover_path,
    }
}

fn map_pref_to_backend_kind(pref: AudioBackendPreferenceDto) -> AudioBackendKind {
    match pref {
        AudioBackendPreferenceDto::OpenSlEs => AudioBackendKind::OpenSlEs,
        _ => AudioBackendKind::AAudio,
    }
}

fn map_backend_kind(kind: AudioBackendKind) -> AudioBackendKindDto {
    match kind {
        AudioBackendKind::AAudio => AudioBackendKindDto::AAudio,
        AudioBackendKind::OpenSlEs => AudioBackendKindDto::OpenSlEs,
        AudioBackendKind::AudioTrack => AudioBackendKindDto::AudioTrack,
        AudioBackendKind::CpalDesktop => AudioBackendKindDto::CpalDesktop,
        AudioBackendKind::Null => AudioBackendKindDto::Null,
    }
}

fn map_toast_code(code: ToastCode) -> ToastCodeDto {
    match code {
        ToastCode::CircuitBreakerTripped => ToastCodeDto::CircuitBreakerTripped,
        ToastCode::TrackLoadFailedSkipping => ToastCodeDto::TrackLoadFailedSkipping,
        ToastCode::WrappedToStart => ToastCodeDto::WrappedToStart,
        ToastCode::WrappedToEnd => ToastCodeDto::WrappedToEnd,
        ToastCode::ListPlaybackFinished => ToastCodeDto::ListPlaybackFinished,
        ToastCode::SleepTimerPaused => ToastCodeDto::SleepTimerPaused,
        ToastCode::SleepTimerStopAfterCurrent => ToastCodeDto::SleepTimerStopAfterCurrent,
        ToastCode::UnsupportedFormatDst => ToastCodeDto::UnsupportedFormatDst,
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

fn map_queue_item(row: QueueItemRow) -> QueueItemDto {
    QueueItemDto {
        track_id: row.track_id,
        title: row.title,
        artist_display: row.artist_display,
        duration_ms: row.duration_ms,
        quality_badge: map_badge(row.quality_badge),
        sample_rate_hz: row.sample_rate_hz,
        bit_depth: row.bit_depth,
        bitrate_bps: row.bitrate_bps,
        thumb_cover_path: row.thumb_cover_path,
    }
}

fn placeholder_queue_item(track_id: i64) -> QueueItemDto {
    QueueItemDto {
        track_id,
        title: String::new(),
        artist_display: String::new(),
        duration_ms: 0,
        quality_badge: QualityBadgeDto::Standard,
        sample_rate_hz: 0,
        bit_depth: 0,
        bitrate_bps: 0,
        thumb_cover_path: None,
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

fn map_cover_palette(cover: CoverRecord) -> CoverPaletteDto {
    CoverPaletteDto {
        cover_hash: cover.cover_hash,
        thumb_path: cover.thumb_path,
        medium_path: cover.medium_path,
        avg_luma: cover.avg_light,
        is_light: cover.is_light,
        is_high_contrast: cover.is_high_contrast,
        luma_std: cover.luma_std,
        top_luma: cover.top_luma,
        bottom_luma: cover.bottom_luma,
        primary_color_argb: cover.primary_color_argb,
        dominant_colors_argb: cover.dominant_colors_argb.to_vec(),
    }
}

pub(crate) fn map_root_kind_to_domain(kind: LibraryRootKindDto) -> LibraryRootKind {
    match kind {
        LibraryRootKindDto::UserFolder => LibraryRootKind::UserFolder,
        LibraryRootKindDto::LegacyDownloadDir => LibraryRootKind::LegacyDownloadDir,
        LibraryRootKindDto::ImportedSandbox => LibraryRootKind::ImportedSandbox,
    }
}

pub(crate) fn map_root_kind_to_dto(kind: LibraryRootKind) -> LibraryRootKindDto {
    match kind {
        LibraryRootKind::UserFolder => LibraryRootKindDto::UserFolder,
        LibraryRootKind::LegacyDownloadDir => LibraryRootKindDto::LegacyDownloadDir,
        LibraryRootKind::ImportedSandbox => LibraryRootKindDto::ImportedSandbox,
    }
}

pub(crate) fn map_root_to_dto(root: LibraryRoot) -> LibraryRootDto {
    LibraryRootDto {
        id: root.id,
        path: root.path,
        display_name: root.display_name,
        kind: map_root_kind_to_dto(root.kind),
        enabled: root.enabled,
        added_at_ms: root.added_at_ms,
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::api::commands::{app, library as lib_cmd, playback, settings};

    fn unique_temp_dir(label: &str) -> PathBuf {
        let mut dir = std::env::temp_dir();
        let unique = format!(
            "windchime_w5_{label}_{}_{}",
            std::process::id(),
            SystemTime::now()
                .duration_since(UNIX_EPOCH)
                .map(|d| d.as_nanos())
                .unwrap_or(0)
        );
        dir.push(unique);
        dir
    }

    #[test]
    fn ffi_contract_engine_roots_settings_and_generation_lifecycle() {
        let dir = unique_temp_dir("contract");
        let db_path = dir.join("windchime.db");
        let cache_dir = dir.join("covers");

        let report = app::init_engine(
            db_path.to_string_lossy().into_owned(),
            cache_dir.to_string_lossy().into_owned(),
        )
        .expect("init_engine should succeed");
        assert_eq!(report.schema_version, library::SCHEMA_VERSION);
        assert_eq!(report.root_count, 0);

        // Empty queue play/toggle guard: MUST remain Stopped when no track is loaded!
        assert_eq!(
            playback::toggle_play_pause().expect("idle toggle"),
            PlaybackStatusDto::Stopped
        );
        playback::play().expect("idle play");
        assert_eq!(
            runtime().playback.lock().unwrap().status,
            PlaybackStatusDto::Stopped
        );

        // Multi-folder library roots (D9) with strict filesystem validation
        let nonexistent = dir.join("does_not_exist_12345");
        assert!(
            lib_cmd::add_library_root(
                nonexistent.to_string_lossy().into_owned(),
                "无效目录".to_string(),
                LibraryRootKindDto::UserFolder,
            )
            .is_err(),
            "nonexistent folder path MUST be rejected"
        );

        let dsd_dir = dir.join("Music").join("DSD");
        let legacy_dir = dir.join("Download").join("铃音");
        std::fs::create_dir_all(&dsd_dir).expect("create dsd_dir");
        std::fs::create_dir_all(&legacy_dir).expect("create legacy_dir");

        let r1 = lib_cmd::add_library_root(
            dsd_dir.to_string_lossy().into_owned(),
            "DSD 母带".to_string(),
            LibraryRootKindDto::UserFolder,
        )
        .expect("add root 1");
        let r2 = lib_cmd::add_library_root(
            legacy_dir.to_string_lossy().into_owned(),
            "旧目录".to_string(),
            LibraryRootKindDto::LegacyDownloadDir,
        )
        .expect("add root 2");
        assert_ne!(r1.id, r2.id);

        lib_cmd::set_library_root_enabled(r2.id, false).expect("disable root 2");
        let roots = lib_cmd::list_library_roots().expect("list roots");
        assert_eq!(roots.len(), 2);
        assert!(!roots.iter().find(|r| r.id == r2.id).unwrap().enabled);

        lib_cmd::remove_library_root(r2.id).expect("remove root 2");
        assert_eq!(
            lib_cmd::list_library_roots()
                .expect("list after remove")
                .len(),
            1
        );

        // Settings & backend fallback preference (D3/D11)
        settings::set_setting("ui.accent_color".to_string(), "#F4C6CE".to_string())
            .expect("set setting");
        assert_eq!(
            settings::get_setting("ui.accent_color".to_string()).expect("get setting"),
            Some("#F4C6CE".to_string())
        );
        settings::set_audio_backend_preference(AudioBackendPreferenceDto::OpenSlEs)
            .expect("set backend preference");
        let diag = app::get_audio_diagnostics().expect("audio diagnostics");
        assert_eq!(diag.preferred_backend, AudioBackendPreferenceDto::OpenSlEs);

        // Monotonic generation_id across queue & seek mutations + large-queue pagination
        let large_ids: Vec<i64> = (1..=1200).collect();
        let g_big = playback::set_queue_and_play(large_ids, 600).expect("set 1200-item queue");
        let page = playback::query_queue_page(550, 100).expect("query middle page of 1200 queue");
        assert_eq!(page.total_count, 1200);
        assert_eq!(page.offset, 550);
        assert_eq!(page.items.len(), 100);
        assert_eq!(page.items[0].track_id, 551);
        assert_eq!(page.current_index, Some(600));

        let g1 = playback::set_queue_and_play(vec![10, 20, 30], 0).expect("set queue");
        assert!(g1 > g_big);
        let g2 = playback::seek_to(42_000).expect("seek");
        assert!(g2 > g1);
        playback::reorder_queue_item(0, 2).expect("reorder queue");
        // Current track moved to index 2; removing index 2 auto-advances/clamps to index 1 and keeps Playing!
        playback::remove_queue_item(2).expect("remove currently playing queue item");
        assert_eq!(runtime().now_playing.lock().unwrap().queue_index, Some(1));
        assert_eq!(
            runtime().playback.lock().unwrap().status,
            PlaybackStatusDto::Playing
        );
        // Removing remaining items stops playback and clears now_playing cleanly
        playback::remove_queue_item(1).expect("remove index 1");
        playback::remove_queue_item(0).expect("remove last item");
        assert_eq!(runtime().now_playing.lock().unwrap().queue_index, None);
        assert_eq!(
            runtime().playback.lock().unwrap().status,
            PlaybackStatusDto::Stopped
        );
        // Sleep timer persistence, live toggle & post-expiry state machine rules:
        playback::set_sleep_timer(600, true).expect("set sleep timer");
        assert_eq!(
            settings::get_setting(SETTING_KEY_SLEEP_STOP_AFTER_CURRENT.to_string())
                .expect("persisted stop_after_current"),
            Some("true".to_string())
        );
        // Cancelling the timer MUST preserve persisted `stop_after_current` preference!
        playback::cancel_sleep_timer().expect("cancel sleep timer");
        {
            let st = runtime().sleep_timer.lock().unwrap();
            assert!(!st.active);
            assert!(st.stop_after_current);
        }

        // Live toggle via `set_setting` updates an active timer without restarting it
        playback::set_queue_and_play(vec![100, 200, 300], 0).expect("queue for sleep tests");
        playback::set_sleep_timer(600, false).expect("start sleep timer with false");
        settings::set_setting(
            SETTING_KEY_SLEEP_STOP_AFTER_CURRENT.to_string(),
            "true".to_string(),
        )
        .expect("live toggle stop_after_current ON");
        {
            let st = runtime().sleep_timer.lock().unwrap();
            assert!(st.active);
            assert!(st.stop_after_current);
        }

        // While counting down (`remaining_sec > 0`), manual track switch keeps timer active!
        playback::next_track().expect("manual next while counting down");
        assert!(runtime().sleep_timer.lock().unwrap().active);

        // Once countdown expires (`remaining_sec == 0`) into `sleep_waiting_track_end`,
        // manual track switch MUST cancel the sleep timer!
        {
            let mut st = runtime().sleep_timer.lock().unwrap();
            st.remaining_sec = 0;
        }
        runtime()
            .sleep_waiting_track_end
            .store(true, Ordering::Release);
        playback::next_track().expect("manual next while waiting for final track end");
        assert!(
            !runtime().sleep_timer.lock().unwrap().active,
            "manual track switch after countdown expiry MUST cancel sleep timer"
        );
        assert!(!runtime().sleep_waiting_track_end.load(Ordering::Acquire));
        assert!(
            runtime().sleep_timer.lock().unwrap().stop_after_current,
            "persisted stop_after_current preference MUST survive manual cancel"
        );

        // Natural TrackEnded while waiting for final track end stops playback cleanly (`Ended`)
        // and deactivates timer while preserving `stop_after_current` preference!
        playback::set_sleep_timer(600, true).expect("re-arm sleep timer");
        {
            let mut st = runtime().sleep_timer.lock().unwrap();
            st.remaining_sec = 0;
        }
        runtime()
            .sleep_waiting_track_end
            .store(true, Ordering::Release);
        runtime().handle_audio_engine_event(AudioEngineEvent::TrackEnded {
            generation_id: runtime().current_generation(),
            gapless_transitioned: false,
        });
        assert_eq!(
            runtime().playback.lock().unwrap().status,
            PlaybackStatusDto::Ended
        );
        assert!(!runtime().sleep_timer.lock().unwrap().active);
        assert!(runtime().sleep_timer.lock().unwrap().stop_after_current);

        // Turning OFF `stop_after_current` while already waiting for final track end pauses immediately!
        playback::set_queue_and_play(vec![100, 200], 0).expect("queue for toggle-off expiry");
        playback::set_sleep_timer(600, true).expect("arm timer for toggle-off");
        {
            let mut st = runtime().sleep_timer.lock().unwrap();
            st.remaining_sec = 0;
        }
        runtime()
            .sleep_waiting_track_end
            .store(true, Ordering::Release);
        settings::set_setting(
            SETTING_KEY_SLEEP_STOP_AFTER_CURRENT.to_string(),
            "false".to_string(),
        )
        .expect("toggle stop_after_current OFF while waiting");
        assert_eq!(
            runtime().playback.lock().unwrap().status,
            PlaybackStatusDto::Paused
        );
        assert!(!runtime().sleep_timer.lock().unwrap().active);
        // Re-enable to verify persistence across cold-restart init_engine below
        settings::set_setting(
            SETTING_KEY_SLEEP_STOP_AFTER_CURRENT.to_string(),
            "true".to_string(),
        )
        .expect("persist stop_after_current=true before cold restart");

        // Verify cold-start snapshot persistence & restore (real DB tracks + prev/next preview)
        let (t1, t2, t3) = runtime()
            .with_db(|conn| {
                let mk = |name: &str, title: &str, fp: &str| library::UpsertTrackInput {
                    path: format!("/music/{name}"),
                    source_type: "library".to_string(),
                    root_dir: "/music".to_string(),
                    parent_dir: "/music".to_string(),
                    file_name: name.to_string(),
                    file_size: 1024,
                    mtime_ms: 1000,
                    inode: None,
                    content_fingerprint: fp.to_string(),
                    format: AudioFormat::Flac,
                    codec: "flac".to_string(),
                    channels: 2,
                    sample_rate_hz: 48_000,
                    bit_depth: 24,
                    bitrate_bps: 1_500_000,
                    duration_ms: 240_000,
                    title: title.to_string(),
                    artist_display: "洛天依".to_string(),
                    explicit_artists: Vec::new(),
                    album_name: "Album".to_string(),
                    album_artist: "洛天依".to_string(),
                    genre: "Pop".to_string(),
                    track_number: None,
                    disc_number: None,
                    year: None,
                    cover_hash: None,
                    has_embedded_lyrics: false,
                    last_seen_gen: 1,
                    added_at_ms: 1000,
                };
                let id1 = library::upsert_track(conn, &mk("01.flac", "Song 1", "fp_r1"))
                    .map_err(|e| ApiError::storage(e.to_string()))?;
                let id2 = library::upsert_track(conn, &mk("02.flac", "Song 2", "fp_r2"))
                    .map_err(|e| ApiError::storage(e.to_string()))?;
                let id3 = library::upsert_track(conn, &mk("03.flac", "Song 3", "fp_r3"))
                    .map_err(|e| ApiError::storage(e.to_string()))?;
                Ok((id1, id2, id3))
            })
            .expect("insert tracks for snapshot test");

        playback::set_play_mode(PlayModeDto::Sequential).expect("set mode");
        {
            let mut q = runtime().queue.lock().unwrap();
            q.navigator.set_queue(3, Some(1));
            q.track_ids = vec![t1, t2, t3];
        }
        playback::seek_to(88_000).expect("seek to 88s");
        runtime().persist_playback_snapshot(true);

        // Simulate app cold restart by clearing the in-memory DB handle and re-initializing
        // against the same SQLite DB
        {
            *runtime().db.lock().unwrap() = None;
        }
        let cold_report = app::init_engine(
            db_path.to_string_lossy().into_owned(),
            cache_dir.to_string_lossy().into_owned(),
        )
        .expect("re-init engine should restore snapshot");
        assert!(!cold_report.was_warm_reattach);

        // Verify warm Activity re-attach (e.g. Android font/theme reload while alive)
        // preserves live Playing state instead of clobbering it back to Paused!
        {
            runtime().playback.lock().unwrap().status = PlaybackStatusDto::Playing;
        }
        let warm_report = app::init_engine(
            db_path.to_string_lossy().into_owned(),
            cache_dir.to_string_lossy().into_owned(),
        )
        .expect("warm re-attach should succeed");
        assert!(warm_report.was_warm_reattach);
        assert_eq!(
            runtime().playback.lock().unwrap().status,
            PlaybackStatusDto::Playing,
            "warm re-attach must NEVER overwrite live Playing status to Paused"
        );
        // Restore Paused for subsequent assertions below
        {
            runtime().playback.lock().unwrap().status = PlaybackStatusDto::Paused;
        }
        {
            let q = runtime().queue.lock().unwrap();
            assert_eq!(q.track_ids, vec![t1, t2, t3]);
            assert_eq!(q.navigator.current_index(), Some(1));
        }
        {
            let pb = runtime().playback.lock().unwrap();
            assert_eq!(pb.status, PlaybackStatusDto::Paused);
            assert_eq!(pb.play_mode, PlayModeDto::Sequential);
        }
        {
            let np = runtime().now_playing.lock().unwrap();
            assert_eq!(np.track.as_ref().map(|t| t.id), Some(t2));
            assert_eq!(np.prev_track.as_ref().map(|t| t.track_id), Some(t1));
            assert_eq!(np.next_track.as_ref().map(|t| t.track_id), Some(t3));
        }
        assert_eq!(runtime().position.lock().unwrap().position_ms, 88_000);
        assert!(
            runtime().sleep_timer.lock().unwrap().stop_after_current,
            "persisted sleep.stop_after_current MUST survive cold restart"
        );

        // Verify gapless transition strictly advances runtime generation so 5Hz PositionEvent
        // ticks NEVER lag behind TrackStarted.generation_id (fixes progress-bar freeze bug!)
        let gen_before_gapless = runtime().current_generation();
        runtime().handle_audio_engine_event(AudioEngineEvent::TrackEnded {
            generation_id: gen_before_gapless,
            gapless_transitioned: true,
        });
        runtime().handle_audio_engine_event(AudioEngineEvent::TrackStarted {
            generation_id: 0,
            source_sample_rate_hz: 44_100,
            output_sample_rate_hz: 44_100,
            duration_ms: 240_000,
        });
        let gen_after_gapless = runtime().current_generation();
        assert!(
            gen_after_gapless > gen_before_gapless,
            "gapless transition MUST bump runtime generation_id"
        );
        assert_eq!(
            runtime().position.lock().unwrap().generation_id,
            gen_after_gapless,
            "PositionEvent.generation_id MUST match runtime current_generation() after gapless"
        );
        // Even if a TrackStarted arrives with a higher generation_id, runtime generation must
        // advance to match so ticker events are never dropped by Flutter.
        let higher = gen_after_gapless + 3;
        runtime().handle_audio_engine_event(AudioEngineEvent::TrackStarted {
            generation_id: higher,
            source_sample_rate_hz: 96_000,
            output_sample_rate_hz: 96_000,
            duration_ms: 180_000,
        });
        assert_eq!(runtime().current_generation(), higher);
        assert_eq!(runtime().position.lock().unwrap().generation_id, higher);

        // W40 #1: By default (`shuffle_keep_current_first == false`), shuffle_queue shuffles ALL
        // tracks including the active song, preserves multiset, updates cursor & keeps Playing
        let sample_ids: Vec<i64> = (1..=12).collect();
        playback::set_queue_and_play(sample_ids.clone(), 4).expect("set 12-track queue");
        assert_eq!(
            runtime().playback.lock().unwrap().status,
            PlaybackStatusDto::Playing
        );
        playback::shuffle_queue().expect("shuffle_queue");
        {
            let q = runtime().queue.lock().unwrap();
            let cur = q.navigator.current_index().expect("current index set");
            assert_eq!(q.track_ids[cur], 5);
            let mut sorted = q.track_ids.clone();
            sorted.sort();
            assert_eq!(sorted, sample_ids);
        }
        assert_eq!(
            runtime().playback.lock().unwrap().status,
            PlaybackStatusDto::Playing
        );

        // W33 / W40 #1: Verify shuffle_keep_current_first == true anchors active track at index 0
        let mut keep_opts = default_audio_options();
        keep_opts.shuffle_keep_current_first = true;
        settings::set_audio_dsp_options(keep_opts).expect("enable keep_current_first");
        playback::set_shuffle_lock(true).expect("enable shuffle_lock");
        assert!(playback::get_shuffle_lock().expect("get shuffle_lock"));
        app::init_engine(
            db_path.to_string_lossy().into_owned(),
            cache_dir.to_string_lossy().into_owned(),
        )
        .expect("re-init engine should restore shuffle_lock");
        assert!(playback::get_shuffle_lock().expect("shuffle_lock persisted"));
        playback::set_queue_and_play(sample_ids.clone(), 5).expect("load with shuffle_lock");
        {
            let q = runtime().queue.lock().unwrap();
            assert_eq!(q.navigator.current_index(), Some(0));
            assert_eq!(q.track_ids[0], 6);
            let mut sorted = q.track_ids.clone();
            sorted.sort();
            assert_eq!(sorted, sample_ids);
        }
        playback::set_shuffle_lock(false).expect("disable shuffle_lock");
        playback::set_queue_and_play(sample_ids.clone(), 5).expect("ordered load after unlock");
        {
            let q = runtime().queue.lock().unwrap();
            assert_eq!(q.track_ids, sample_ids);
            assert_eq!(q.navigator.current_index(), Some(5));
        }

        // W33: Verify append_to_queue & insert_play_next multi-insert memory + reset on switch
        playback::set_queue_and_play(vec![10, 20, 30], 0).expect("queue for play-next test");
        playback::append_to_queue(40).expect("append 40");
        assert_eq!(
            runtime().queue.lock().unwrap().track_ids,
            vec![10, 20, 30, 40]
        );
        playback::insert_play_next(901).expect("insert 901");
        playback::insert_play_next(902).expect("insert 902");
        assert_eq!(
            runtime().queue.lock().unwrap().track_ids,
            vec![10, 901, 902, 20, 30, 40]
        );
        playback::next_track().expect("advance to 901 resets play-next offset");
        assert_eq!(
            runtime().queue.lock().unwrap().navigator.current_index(),
            Some(1)
        );
        playback::insert_play_next(903).expect("insert 903 after track switch");
        assert_eq!(
            runtime().queue.lock().unwrap().track_ids,
            vec![10, 901, 903, 902, 20, 30, 40]
        );

        // W34: Verify internal playlist CRUD, export/import m3u8, share paths (.lrc), and delete_track_files
        let w34_dir = dir.join("w34_tracks");
        std::fs::create_dir_all(&w34_dir).expect("create w34_tracks");
        let audio_file = w34_dir.join("hello.flac");
        let lrc_file = w34_dir.join("hello.lrc");
        std::fs::write(&audio_file, b"fake-flac-bytes").expect("write audio");
        std::fs::write(&lrc_file, b"[00:00.00]Hello").expect("write lrc");
        let w34_tid = runtime()
            .with_db(|conn| {
                library::upsert_track(
                    conn,
                    &library::UpsertTrackInput {
                        path: audio_file.to_string_lossy().into_owned(),
                        source_type: "library".to_string(),
                        root_dir: w34_dir.to_string_lossy().into_owned(),
                        parent_dir: w34_dir.to_string_lossy().into_owned(),
                        file_name: "hello.flac".to_string(),
                        file_size: 15,
                        mtime_ms: 1000,
                        inode: None,
                        content_fingerprint: "fp_w34_hello".to_string(),
                        format: AudioFormat::Flac,
                        codec: "flac".to_string(),
                        channels: 2,
                        sample_rate_hz: 44_100,
                        bit_depth: 16,
                        bitrate_bps: 900_000,
                        duration_ms: 120_000,
                        title: "Hello".to_string(),
                        artist_display: "Tester".to_string(),
                        explicit_artists: Vec::new(),
                        album_name: "TestAlbum".to_string(),
                        album_artist: "Tester".to_string(),
                        genre: "Pop".to_string(),
                        track_number: None,
                        disc_number: None,
                        year: None,
                        cover_hash: None,
                        has_embedded_lyrics: false,
                        last_seen_gen: 1,
                        added_at_ms: 1000,
                    },
                )
                .map_err(|e| ApiError::storage(e.to_string()))
            })
            .expect("insert w34 track");

        let pl = lib_cmd::create_playlist("W34 歌单".to_string()).expect("create playlist");
        assert!(lib_cmd::add_track_to_playlist(pl.id, w34_tid).expect("add track to playlist"));
        lib_cmd::rename_playlist(pl.id, "W34 重命名".to_string()).expect("rename playlist");
        let export_path = dir.join("w34_export.m3u");
        assert_eq!(
            lib_cmd::export_playlist_m3u(
                pl.id,
                export_path.to_string_lossy().into_owned(),
                false,
                None,
            )
            .expect("export m3u"),
            1
        );
        let imported = lib_cmd::import_m3u_as_internal_playlist(
            export_path.to_string_lossy().into_owned(),
            Some("W34 导入".to_string()),
        )
        .expect("import m3u as internal");
        assert_eq!(imported.matched_tracks, 1);

        let share_paths = lib_cmd::get_track_share_paths(w34_tid).expect("share paths");
        assert_eq!(share_paths.len(), 2);

        playback::set_queue_and_play(vec![w34_tid], 0).expect("queue w34 track");
        let del_report = lib_cmd::delete_track_files(w34_tid).expect("delete_track_files");
        assert!(del_report.deleted_lrc_path.is_some());
        assert!(!audio_file.exists());
        assert!(!lrc_file.exists());
        assert!(runtime().queue.lock().unwrap().track_ids.is_empty());

        lib_cmd::delete_playlist(pl.id).expect("delete playlist");
        lib_cmd::delete_playlist(imported.playlist_id).expect("delete imported playlist");

        // W37 / W40: Verify advanced audio DSP options persist across cold restart & appear in diagnostics
        let custom_opts = AudioAdvancedOptionsDto {
            gapless_enabled: false,
            fade_enabled: true,
            fade_duration_ms: 350,
            buffer_preset: AudioBufferPresetDto::Custom,
            custom_buffer_ms: 140,
            src_mode: AudioSrcModeDto::Fixed96k,
            shuffle_keep_current_first: true,
        };
        settings::set_audio_dsp_options(custom_opts).expect("set audio dsp options");
        app::init_engine(
            db_path.to_string_lossy().into_owned(),
            cache_dir.to_string_lossy().into_owned(),
        )
        .expect("re-init engine restores audio dsp options");
        assert_eq!(
            settings::get_audio_dsp_options().expect("get audio dsp options"),
            custom_opts
        );
        let d_after = app::get_audio_diagnostics().expect("diagnostics after dsp options");
        assert!(!d_after.gapless_enabled);
        assert!(d_after.fade_enabled);
        assert_eq!(d_after.fade_duration_ms, 350);
        assert_eq!(d_after.buffer_preset, AudioBufferPresetDto::Custom);
        assert_eq!(d_after.custom_buffer_ms, 140);
        assert_eq!(d_after.src_mode, AudioSrcModeDto::Fixed96k);
        assert!(d_after.shuffle_keep_current_first);

        // Verify reset_app_data wipes roots, settings, tracks, queue & cover cache cleanly
        playback::set_shuffle_lock(true).expect("enable shuffle_lock before reset");
        std::fs::write(cache_dir.join("dummy.webp"), b"test").expect("write dummy cover");
        app::reset_app_data().expect("reset_app_data");
        assert!(lib_cmd::list_library_roots()
            .expect("roots after reset")
            .is_empty());
        assert_eq!(
            settings::get_setting("ui.accent_color".to_string()).expect("setting after reset"),
            None
        );
        assert!(runtime().queue.lock().unwrap().track_ids.is_empty());
        assert!(!runtime().sleep_timer.lock().unwrap().stop_after_current);
        assert!(!playback::get_shuffle_lock().expect("shuffle_lock reset"));
        assert!(!cache_dir.join("dummy.webp").exists());

        let _ = std::fs::remove_dir_all(&dir);
    }
}
