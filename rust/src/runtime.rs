//! Internal runtime state and StreamSink hub backing the `crate::api` FFI contract.

use std::collections::HashMap;
use std::path::PathBuf;
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::{Arc, Mutex, OnceLock};
use std::time::{SystemTime, UNIX_EPOCH};

use rusqlite::Connection;
use windchime_bridge::audio::GenerationCounter;
use windchime_bridge::library::{self, LibraryRoot, LibraryRootKind};

use crate::api::dto::{
    ApiError, ApiErrorCode, AudioBackendKindDto, AudioBackendPreferenceDto, AudioDiagnosticsDto,
    EngineInitReportDto, LibraryEvent, LibraryRootDto, LibraryRootKindDto, LibraryScopeDto,
    NowPlayingEvent, PlayModeDto, PlaybackStateEvent, PlaybackStatusDto, PositionEvent, QueueEvent,
    QueueItemDto, SleepTimerEvent, ToastCodeDto, ToastEvent,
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

struct QueueState {
    items: Vec<QueueItemDto>,
    current_index: Option<u32>,
}

pub(crate) struct EngineRuntime {
    generation: GenerationCounter,
    scan_job_seq: AtomicU64,
    active_scans: Mutex<HashMap<u64, Arc<AtomicBool>>>,
    db: Mutex<Option<DbHandle>>,
    playback: Mutex<PlaybackStateEvent>,
    now_playing: Mutex<NowPlayingEvent>,
    position: Mutex<PositionEvent>,
    queue: Mutex<QueueState>,
    sleep_timer: Mutex<SleepTimerEvent>,
    backend_pref: Mutex<AudioBackendPreferenceDto>,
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
        Self {
            generation: GenerationCounter::new(1),
            scan_job_seq: AtomicU64::new(0),
            active_scans: Mutex::new(HashMap::new()),
            db: Mutex::new(None),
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
            }),
            position: Mutex::new(PositionEvent {
                generation_id: 1,
                position_ms: 0,
                duration_ms: 0,
            }),
            queue: Mutex::new(QueueState {
                items: Vec::new(),
                current_index: None,
            }),
            sleep_timer: Mutex::new(SleepTimerEvent {
                active: false,
                remaining_sec: 0,
                stop_after_current: false,
            }),
            backend_pref: Mutex::new(AudioBackendPreferenceDto::Auto),
            playback_sink: Mutex::new(None),
            now_playing_sink: Mutex::new(None),
            position_sink: Mutex::new(None),
            queue_sink: Mutex::new(None),
            sleep_timer_sink: Mutex::new(None),
            library_sink: Mutex::new(None),
            toast_sink: Mutex::new(None),
        }
    }

    pub(crate) fn current_generation(&self) -> u64 {
        self.generation.current()
    }

    pub(crate) fn bump_generation(&self) -> u64 {
        self.generation.bump()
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

        let conn =
            library::open_database(&db_path_buf).map_err(|e| ApiError::storage(e.to_string()))?;
        let roots =
            library::list_library_roots(&conn).map_err(|e| ApiError::storage(e.to_string()))?;
        let migration_v08_done = library::get_kv(&conn, "migration_v08_done")
            .map_err(|e| ApiError::storage(e.to_string()))?
            .as_deref()
            == Some("1");

        let mut guard = self
            .db
            .lock()
            .map_err(|_| ApiError::internal("db mutex poisoned"))?;
        *guard = Some(DbHandle {
            path: db_path_buf,
            cover_cache_dir: cache_dir_buf,
            conn,
        });

        Ok(EngineInitReportDto {
            db_path,
            cover_cache_dir,
            schema_version: library::SCHEMA_VERSION,
            root_count: roots.len() as u32,
            migration_v08_done,
        })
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
        let snapshot = {
            let guard = self
                .queue
                .lock()
                .map_err(|_| ApiError::internal("queue mutex poisoned"))?;
            QueueEvent::Snapshot {
                items: guard.items.clone(),
                current_index: guard.current_index,
                generation_id: self.current_generation(),
            }
        };
        let _ = sink.add(snapshot);
        *self
            .queue_sink
            .lock()
            .map_err(|_| ApiError::internal("queue sink mutex poisoned"))? = Some(sink);
        Ok(())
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
    // Playback & diagnostics state mutations (filled with real audio engine in G1)
    // ------------------------------------------------------------------------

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

    pub(crate) fn toggle_play_pause(&self) -> Result<PlaybackStatusDto, ApiError> {
        let next = {
            let mut state = self
                .playback
                .lock()
                .map_err(|_| ApiError::internal("playback mutex poisoned"))?;
            state.status = match state.status {
                PlaybackStatusDto::Playing => PlaybackStatusDto::Paused,
                PlaybackStatusDto::Paused
                | PlaybackStatusDto::Stopped
                | PlaybackStatusDto::Ended => PlaybackStatusDto::Playing,
                PlaybackStatusDto::Buffering => PlaybackStatusDto::Paused,
            };
            state.generation_id = self.current_generation();
            let cloned = state.clone();
            drop(state);
            self.emit_playback(cloned.clone());
            cloned.status
        };
        Ok(next)
    }

    pub(crate) fn set_play_mode(&self, mode: PlayModeDto) -> Result<(), ApiError> {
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
        Ok(())
    }

    pub(crate) fn set_volume(&self, volume: f32) -> Result<(), ApiError> {
        if !volume.is_finite() {
            return Err(ApiError::invalid_argument("volume must be finite"));
        }
        let clamped = volume.clamp(0.0, 1.0);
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
        self.emit_position(event);
        Ok(gen_id)
    }

    pub(crate) fn set_queue_items(
        &self,
        items: Vec<QueueItemDto>,
        start_index: Option<u32>,
    ) -> Result<u64, ApiError> {
        if let Some(idx) = start_index {
            if idx as usize >= items.len() && !items.is_empty() {
                return Err(ApiError::invalid_argument(format!(
                    "start_index {idx} out of bounds for queue length {}",
                    items.len()
                )));
            }
        }
        let gen_id = self.bump_generation();
        let event = {
            let mut q = self
                .queue
                .lock()
                .map_err(|_| ApiError::internal("queue mutex poisoned"))?;
            q.items = items;
            q.current_index = if q.items.is_empty() {
                None
            } else {
                start_index
            };
            QueueEvent::Snapshot {
                items: q.items.clone(),
                current_index: q.current_index,
                generation_id: gen_id,
            }
        };
        self.emit_queue(event);
        Ok(gen_id)
    }

    pub(crate) fn play_queue_index(&self, index: u32) -> Result<u64, ApiError> {
        let gen_id = self.bump_generation();
        let event = {
            let mut q = self
                .queue
                .lock()
                .map_err(|_| ApiError::internal("queue mutex poisoned"))?;
            if index as usize >= q.items.len() {
                return Err(ApiError::new(
                    ApiErrorCode::NotFound,
                    format!("queue index {index} out of range (len={})", q.items.len()),
                ));
            }
            q.current_index = Some(index);
            QueueEvent::Snapshot {
                items: q.items.clone(),
                current_index: q.current_index,
                generation_id: gen_id,
            }
        };
        self.emit_queue(event);
        Ok(gen_id)
    }

    pub(crate) fn remove_queue_item(&self, index: u32) -> Result<(), ApiError> {
        let gen_id = self.bump_generation();
        let event = {
            let mut q = self
                .queue
                .lock()
                .map_err(|_| ApiError::internal("queue mutex poisoned"))?;
            if index as usize >= q.items.len() {
                return Err(ApiError::not_found(format!(
                    "queue index {index} out of range"
                )));
            }
            q.items.remove(index as usize);
            q.current_index = match q.current_index {
                None => None,
                Some(_) if q.items.is_empty() => None,
                Some(cur) if index < cur => Some(cur - 1),
                Some(cur) if index == cur => Some(cur.min((q.items.len() - 1) as u32)),
                Some(cur) => Some(cur),
            };
            QueueEvent::Removed {
                index,
                current_index: q.current_index,
                generation_id: gen_id,
            }
        };
        self.emit_queue(event);
        Ok(())
    }

    pub(crate) fn reorder_queue_item(
        &self,
        from_index: u32,
        to_index: u32,
    ) -> Result<(), ApiError> {
        let gen_id = self.bump_generation();
        let event = {
            let mut q = self
                .queue
                .lock()
                .map_err(|_| ApiError::internal("queue mutex poisoned"))?;
            let len = q.items.len();
            if from_index as usize >= len || to_index as usize >= len {
                return Err(ApiError::invalid_argument(format!(
                    "reorder indices ({from_index} -> {to_index}) out of bounds for queue len {len}"
                )));
            }
            let item = q.items.remove(from_index as usize);
            q.items.insert(to_index as usize, item);
            q.current_index = q.current_index.map(|cur| {
                if cur == from_index {
                    to_index
                } else if from_index < cur && cur <= to_index {
                    cur - 1
                } else if to_index <= cur && cur < from_index {
                    cur + 1
                } else {
                    cur
                }
            });
            QueueEvent::Reordered {
                from_index,
                to_index,
                current_index: q.current_index,
                generation_id: gen_id,
            }
        };
        self.emit_queue(event);
        Ok(())
    }

    pub(crate) fn set_sleep_timer(
        &self,
        duration_sec: u32,
        stop_after_current: bool,
    ) -> Result<(), ApiError> {
        if duration_sec == 0 {
            return Err(ApiError::invalid_argument(
                "sleep timer duration_sec must be greater than 0",
            ));
        }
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
        Ok(())
    }

    pub(crate) fn cancel_sleep_timer(&self) -> Result<(), ApiError> {
        let event = {
            let mut timer = self
                .sleep_timer
                .lock()
                .map_err(|_| ApiError::internal("sleep_timer mutex poisoned"))?;
            timer.active = false;
            timer.remaining_sec = 0;
            timer.stop_after_current = false;
            *timer
        };
        self.emit_sleep_timer(event);
        Ok(())
    }

    pub(crate) fn set_backend_preference(
        &self,
        pref: AudioBackendPreferenceDto,
    ) -> Result<(), ApiError> {
        *self
            .backend_pref
            .lock()
            .map_err(|_| ApiError::internal("backend_pref mutex poisoned"))? = pref;
        Ok(())
    }

    pub(crate) fn audio_diagnostics(&self) -> Result<AudioDiagnosticsDto, ApiError> {
        let preferred_backend = *self
            .backend_pref
            .lock()
            .map_err(|_| ApiError::internal("backend_pref mutex poisoned"))?;
        #[cfg(target_os = "android")]
        let active_backend = match preferred_backend {
            AudioBackendPreferenceDto::OpenSlEs => AudioBackendKindDto::OpenSlEs,
            AudioBackendPreferenceDto::AudioTrack => AudioBackendKindDto::AudioTrack,
            AudioBackendPreferenceDto::Auto | AudioBackendPreferenceDto::AAudio => {
                AudioBackendKindDto::AAudio
            }
        };
        #[cfg(not(target_os = "android"))]
        let active_backend = AudioBackendKindDto::CpalDesktop;

        Ok(AudioDiagnosticsDto {
            active_backend,
            preferred_backend,
            source_sample_rate_hz: None,
            actual_output_sample_rate_hz: None,
            xrun_count: 0,
        })
    }
}

pub(crate) fn map_root_kind_to_domain(kind: LibraryRootKindDto) -> LibraryRootKind {
    match kind {
        LibraryRootKindDto::UserFolder => LibraryRootKind::UserFolder,
        LibraryRootKindDto::LegacyDownloadDir => LibraryRootKind::LegacyDownloadDir,
        LibraryRootKindDto::ImportedSandbox => LibraryRootKind::ImportedSandbox,
    }
}

pub(crate) fn map_root_to_dto(root: LibraryRoot) -> LibraryRootDto {
    LibraryRootDto {
        id: root.id,
        path: root.path,
        display_name: root.display_name,
        kind: match root.kind {
            LibraryRootKind::UserFolder => LibraryRootKindDto::UserFolder,
            LibraryRootKind::LegacyDownloadDir => LibraryRootKindDto::LegacyDownloadDir,
            LibraryRootKind::ImportedSandbox => LibraryRootKindDto::ImportedSandbox,
        },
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
        assert_eq!(report.schema_version, 1);
        assert_eq!(report.root_count, 0);
        assert!(!report.migration_v08_done);

        // Multi-folder library roots (D9)
        let r1 = lib_cmd::add_library_root(
            "/storage/emulated/0/Music/DSD".to_string(),
            "DSD 母带".to_string(),
            LibraryRootKindDto::UserFolder,
        )
        .expect("add root 1");
        let r2 = lib_cmd::add_library_root(
            "/storage/emulated/0/Download/铃音".to_string(),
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

        // Monotonic generation_id across queue & seek mutations
        let g1 = playback::set_queue_and_play(vec![10, 20, 30], 0).expect("set queue");
        let g2 = playback::seek_to(42_000).expect("seek");
        assert!(g2 > g1);
        playback::reorder_queue_item(0, 2).expect("reorder queue");
        playback::remove_queue_item(1).expect("remove queue item");
        playback::set_sleep_timer(600, true).expect("set sleep timer");
        playback::cancel_sleep_timer().expect("cancel sleep timer");

        let _ = std::fs::remove_dir_all(&dir);
    }
}
