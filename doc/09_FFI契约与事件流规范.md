# 09｜WindChime（铃音）FFI 契约、事件流与错误码规范

> **状态**：v1.0 定稿（G0 / W5） ｜ **日期**：2026-12-08
> **对应代码**：`rust/src/api/`（唯一 `flutter_rust_bridge` v2 可见边界） → 自动生成 `lib/src/rust/`
> **裁决依据**：[doc/08 §4](08_Rust与Flutter重构实施规划书.md) 与 [AGENTS.md](../AGENTS.md)（D1–D12）

---

## 1. 边界铁律

1. **单一 FFI 可见层**：只有 `rust/src/api/`（`rust_lib_windchime`）直接暴露 `flutter_rust_bridge` API；6 个领域 Crate（`windchime_{dsp,audio,metadata,visual,library,core}`）严禁依赖 `flutter_rust_bridge` 或暴露 Android 专属类型，由 `scripts/check-architecture.{ps1,sh}` 在 CI 强守护。
2. **命令按域拆分**：`rust/src/api/mod.rs` 只做模块声明与 `pub use`，具体命令分为：
   - `commands/app.rs`：引擎初始化、工作区诊断、音频输出诊断
   - `commands/playback.rs`：播放控制、队列操作、睡眠定时
   - `commands/library.rs`：多根目录管理（D9）、增量/完整扫描、分页曲目/分组查询、搜索、收藏、`.m3u` 导入、封面调色板、文件夹浏览
   - `commands/settings.rs`：强类型设置读写与输出后端回退（D3 / D11）
   - `commands/migrate.rs`：旧版 v0.8 四份不可再生数据两阶段只读迁移与干跑报告（D6）
3. **零 Base64 跨桥传图**：封面一律通过 `thumb_path`（`128×128` WebP）与 `medium_path`（`720×720` WebP）磁盘路径传递，Flutter 使用 `FileImage` 直接加载。
4. **结构化事件码，不跨桥传本地化中文串**：Rust 仅推送 `ToastCodeDto` 与 `ApiErrorCode`，所有猫狐颜文字提示语均由 Flutter 侧词典映射。

---

## 2. `generation_id` 世代号语义

`generation_id: u64` 为全局严格单调递增的无符号整数，用于彻底消除异步回调乱序：

| 场景 | 递增时机 | 消费端规则 |
| :--- | :--- | :--- |
| **切歌 / 换队** | 每次 `now_playing` 变更或队列重构 | Flutter 丢弃所有 `event.generationId < lastAppliedNowPlayingGen` 的事件，杜绝快速切歌后旧封面亮度反写主题 |
| **拖拽 Seek** | 每次用户触发 `seek_to(position_ms)` | 解码线程立即作废旧世代解码缓冲并清空 SPSC RingBuffer；Flutter 忽略旧世代 `position` 帧，避免进度条回弹抖动 |
| **重连订阅** | Flutter 重建监听重新订阅某条流 | Rust 立即推送当前最新快照（携带最新 `generation_id`），UI 自动对齐状态 |

---

## 3. 七条响应式事件流（Rust → Flutter）

| 流函数 | Payload DTO | 触发频率与语义 |
| :--- | :--- | :--- |
| `stream_playback_state` | `PlaybackStateEvent` | 仅在播放状态、播放模式、音量、当前收藏状态跃迁时推送 |
| `stream_now_playing` | `NowPlayingEvent` | 切歌或当前曲目元数据/封面调色板更新时推送（含 `generation_id`、`queue_index`、`track`、`cover_palette`） |
| `stream_position` | `PositionEvent` | 仅 `Playing` 态每 `200ms` 推送（暂停零推送）；Seek 时立即推一帧 |
| `stream_queue` | `QueueEvent` | `Snapshot` / `Reordered` / `Removed` / `Cleared`（彻底取代旧 `_skip_next_render`） |
| `stream_sleep_timer` | `SleepTimerEvent` | 仅定时激活时 1Hz 推送（`active`、`remaining_sec`、`stop_after_current`） |
| `stream_library_events` | `LibraryEvent` | `ScanStarted` / `ScanProgress` / `ScanCompleted` / `ScanCancelled` / `LibraryUpdated` |
| `stream_toast` | `ToastEvent` | 离散业务事件推送（`ToastCodeDto` + 可选技术明细 `detail`） |

---

## 4. 命令清单（按域）

### 4.1 `commands/app.rs`
- `init_engine(db_path: String, cover_cache_dir: String) -> Result<EngineInitReportDto, ApiError>`
- `get_workspace_diagnostics() -> WorkspaceDiagnosticsDto`（sync）
- `get_audio_diagnostics() -> Result<AudioDiagnosticsDto, ApiError>`（上报真实输出采样率 D8、`xrun_count`、当前后端）

### 4.2 `commands/playback.rs`
- `play() / pause() / toggle_play_pause() / stop()`
- `next_track() / prev_track()`
- `seek_to(position_ms: u64) -> Result<u64, ApiError>`（返回新 `generation_id`）
- `set_play_mode(mode: PlayModeDto)`
- `set_volume(volume: f32)`（`0.0..=1.0`）
- `set_queue_and_play(track_ids: Vec<i64>, start_index: u32) -> Result<u64, ApiError>`
- `play_queue_index(index: u32) -> Result<u64, ApiError>`
- `remove_queue_item(index: u32)`
- `reorder_queue_item(from_index: u32, to_index: u32)`
- `set_sleep_timer(duration_sec: u32, stop_after_current: bool)`
- `cancel_sleep_timer()`

### 4.3 `commands/library.rs`（含 D9 多根目录管理 & D7 最小搜索）
- `list_library_roots() -> Result<Vec<LibraryRootDto>, ApiError>`
- `add_library_root(path: String, display_name: String, kind: LibraryRootKindDto) -> Result<LibraryRootDto, ApiError>`
- `set_library_root_enabled(root_id: i64, enabled: bool) -> Result<(), ApiError>`
- `remove_library_root(root_id: i64) -> Result<(), ApiError>`
- `start_scan(full_rescan: bool) -> Result<u64, ApiError>`（返回 `job_id`）
- `cancel_scan(job_id: u64) -> Result<(), ApiError>`
- `query_tracks(filter: TrackFilterDto, page: PageRequestDto) -> Result<TrackPageDto, ApiError>`
- `query_groups(kind: GroupKindDto, page: PageRequestDto) -> Result<GroupPageDto, ApiError>`
- `search_tracks(query: String, page: PageRequestDto) -> Result<TrackPageDto, ApiError>`
- `get_track_detail(track_id: i64) -> Result<TrackDetailDto, ApiError>`
- `get_cover_palette(cover_hash: String) -> Result<Option<CoverPaletteDto>, ApiError>`
- `toggle_favorite(track_id: i64) -> Result<bool, ApiError>`
- `import_m3u(file_path: String) -> Result<M3uImportReportDto, ApiError>`
- `list_folder_entries(dir_path: Option<String>) -> Result<FolderListingDto, ApiError>`

### 4.4 `commands/settings.rs`
- `get_setting(key: String) -> Result<Option<String>, ApiError>`
- `set_setting(key: String, value: String) -> Result<(), ApiError>`
- `get_all_settings() -> Result<Vec<SettingEntryDto>, ApiError>`
- `set_audio_backend_preference(backend: AudioBackendPreferenceDto) -> Result<(), ApiError>`

### 4.5 `commands/migrate.rs`
- `dry_run_legacy_migration(legacy_dir: String) -> Result<MigrationReportDto, ApiError>`
- `execute_legacy_migration(legacy_dir: String) -> Result<MigrationReportDto, ApiError>`
- `get_migration_status() -> Result<MigrationStatusDto, ApiError>`

---

## 5. 错误码表（`ApiErrorCode`）

| 错误码 | 含义 | 典型触发 |
| :--- | :--- | :--- |
| `InvalidArgument` | 入参非法 | 空路径、越界索引、无效分页 |
| `NotInitialized` | 引擎未初始化 | 未调用 `init_engine` 前访问曲库/配置 |
| `NotFound` | 目标不存在 | 曲目 ID / 根目录 ID / 歌单文件不存在 |
| `UnsupportedFormat` | 不支持的音频格式 | 检测到 `.dst` 或未支持编码 |
| `AudioBackend` | 音频输出后端故障 | 设备打开失败或断连 |
| `Storage` | SQLite 或文件系统错误 | 磁盘写失败、数据库版本不兼容 |
| `Migration` | 旧版数据迁移异常 | 源目录不可读或事务回滚 |
| `PermissionDenied` | 存储或系统权限不足 | Android 目录无读权限 |
| `Cancelled` | 任务被主动取消 | 扫描被 `cancel_scan` 中断 |
| `Internal` | 内部状态锁或线程异常 | 内部不可预期故障 |
