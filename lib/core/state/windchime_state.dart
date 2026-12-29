import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';
import 'package:windchime/core/platform/platform_bridge.dart';
import 'package:windchime/core/platform/windchime_haptics.dart';
import 'package:windchime/core/state/navigation_state.dart';
import 'package:windchime/core/l10n/windchime_copywriting.dart';
import 'package:windchime/core/ui_host/windchime_ui_mode.dart';
import 'package:windchime/ui/fluid_ui/theme/windchime_glass_theme.dart';
import 'package:windchime/core/l10n/windchime_l10n.dart';
import 'package:windchime/src/rust/api/commands/app.dart' as rust_app;
import 'package:windchime/src/rust/api/commands/library.dart' as rust_lib;
import 'package:windchime/src/rust/api/commands/playback.dart' as rust_pb;
import 'package:windchime/src/rust/api/commands/settings.dart' as rust_set;
import 'package:windchime/src/rust/api/dto.dart';
import 'package:windchime/src/rust/api/streams.dart' as rust_streams;

/// All 11 library browsing dimensions (9 legacy + Hi-Res & DSD, doc/03 §3.1).
enum LibraryTabId {
  all('all', '所有歌曲'),
  folders('folders', '文件夹'),
  externalTracks('external', '外部歌曲'),
  playlists('playlists', '播放列表'),
  favorites('favorites', '我的喜欢'),
  artists('artists', '歌手'),
  albums('albums', '专辑'),
  albumArtists('album_artists', '专辑作者'),
  genres('genres', '流派'),
  hiRes('hi_res', 'Hi-Res'),
  dsd('dsd', 'DSD');

  const LibraryTabId(this.key, this.label);
  final String key;
  final String label;

  static LibraryTabId? fromKey(String key) {
    for (final tab in values) {
      if (tab.key == key) return tab;
    }
    return null;
  }
}

/// Ordered user-configurable library tab preference entry.
@immutable
class LibraryTabEntry {
  const LibraryTabEntry({required this.id, required this.enabled});

  final LibraryTabId id;
  final bool enabled;

  LibraryTabEntry copyWith({bool? enabled}) {
    return LibraryTabEntry(id: id, enabled: enabled ?? this.enabled);
  }
}

/// Engine startup status snapshot.
@immutable
class EngineBootstrapState {
  const EngineBootstrapState({
    this.ready = false,
    this.error,
    this.report,
    this.diagnostics,
  });

  final bool ready;
  final String? error;
  final EngineInitReportDto? report;
  final AudioDiagnosticsDto? diagnostics;

  EngineBootstrapState copyWith({
    bool? ready,
    String? error,
    EngineInitReportDto? report,
    AudioDiagnosticsDto? diagnostics,
  }) {
    return EngineBootstrapState(
      ready: ready ?? this.ready,
      error: error,
      report: report ?? this.report,
      diagnostics: diagnostics ?? this.diagnostics,
    );
  }
}

/// Lightweight 5Hz playback progress state isolated from `playbackProvider` so
/// 200ms position ticks ONLY repaint progress bars and never trigger full-screen rebuilds.
@immutable
class PlaybackPositionState {
  const PlaybackPositionState({
    required this.generationId,
    this.positionMs = 0,
    this.durationMs = 0,
    this.isScrubbing = false,
  });

  factory PlaybackPositionState.initial() =>
      PlaybackPositionState(generationId: BigInt.zero);

  final BigInt generationId;
  final int positionMs;
  final int durationMs;
  final bool isScrubbing;

  double get ratio =>
      durationMs > 0 ? (positionMs / durationMs).clamp(0.0, 1.0) : 0.0;

  PlaybackPositionState copyWith({
    BigInt? generationId,
    int? positionMs,
    int? durationMs,
    bool? isScrubbing,
  }) {
    return PlaybackPositionState(
      generationId: generationId ?? this.generationId,
      positionMs: positionMs ?? this.positionMs,
      durationMs: durationMs ?? this.durationMs,
      isScrubbing: isScrubbing ?? this.isScrubbing,
    );
  }
}

/// Strips the final file extension matching original `extract_filename.cpp` (`meta[0][0]`).
String stripAudioExtension(String fileName) {
  final slash = fileName.lastIndexOf(RegExp(r'[/\\]'));
  final base = slash >= 0 ? fileName.substring(slash + 1) : fileName;
  final dot = base.lastIndexOf('.');
  if (dot > 0) {
    return base.substring(0, dot);
  }
  return base;
}

/// Merged real-time playback snapshot driven by Streams 1 & 2 with strict
/// `generation_id` stale-packet filtering (doc/06 B8 & doc/09).
@immutable
class PlaybackViewState {
  const PlaybackViewState({
    required this.generationId,
    this.status = PlaybackStatusDto.stopped,
    this.playMode = PlayModeDto.listLoop,
    this.isFavorite = false,
    this.volume = 1.0,
    this.queueIndex,
    this.track,
    this.coverPalette,
    this.prevTrack,
    this.nextTrack,
    this.positionMs = 0,
    this.durationMs = 0,
    this.isScrubbing = false,
    this.trackSwitchDirection = 1,
    this.trackSwitchSeq = 0,
  });

  factory PlaybackViewState.initial() =>
      PlaybackViewState(generationId: BigInt.zero);

  final BigInt generationId;
  final PlaybackStatusDto status;
  final PlayModeDto playMode;
  final bool isFavorite;
  final double volume;
  final int? queueIndex;
  final TrackDetailDto? track;
  final CoverPaletteDto? coverPalette;
  final MiniTrackPreviewDto? prevTrack;
  final MiniTrackPreviewDto? nextTrack;
  final int positionMs;
  final int durationMs;
  final bool isScrubbing;
  /// `+1` for Next track / auto-advance, `-1` for Previous track.
  final int trackSwitchDirection;
  final int trackSwitchSeq;

  // Guard: never report Playing (nor spin vinyl) when no track is loaded.
  bool get isPlaying => status == PlaybackStatusDto.playing && track != null;
  // Default `CD.png` backdrop has high pearl luminance (L > 128), so idle defaults to light cover!
  bool get isLightCover => coverPalette?.isLight ?? true;

  /// Mini-bar display title matching original `taskbar/js/update.js:15` (`meta[0][0]`):
  /// filename without extension (typically `Artist - Title`), fallback `'未知歌曲'`.
  String get miniBarDisplayTitle {
    final t = track;
    if (t == null) return '未知歌曲';
    final stem = stripAudioExtension(t.fileName).trim();
    return stem.isNotEmpty ? stem : t.title;
  }

  /// Localized mini-bar title (`Unknown Track` / `未知歌曲` when idle).
  String miniBarTitleFor(WindChimeL10n l10n) {
    final t = track;
    if (t == null) return l10n.unknownTrack;
    final stem = stripAudioExtension(t.fileName).trim();
    return stem.isNotEmpty ? stem : t.title;
  }

  /// Best high-res cover path for Page 1 vinyl & ambient backdrop.
  String? get activeMediumCoverPath =>
      coverPalette?.mediumPath.isNotEmpty == true
      ? coverPalette!.mediumPath
      : track?.mediumCoverPath ?? track?.thumbCoverPath;

  /// Compact 128px cover path for Mini-bar thumbnail.
  String? get activeThumbCoverPath => coverPalette?.thumbPath.isNotEmpty == true
      ? coverPalette!.thumbPath
      : track?.thumbCoverPath ?? track?.mediumCoverPath;

  List<Color> get dominantColors {
    final raw = coverPalette?.dominantColorsArgb;
    if (raw == null || raw.isEmpty) return const [];
    return raw.map((argb) => Color(argb)).toList(growable: false);
  }

  PlaybackViewState copyWith({
    BigInt? generationId,
    PlaybackStatusDto? status,
    PlayModeDto? playMode,
    bool? isFavorite,
    double? volume,
    int? queueIndex,
    bool clearQueueIndex = false,
    TrackDetailDto? track,
    bool clearTrack = false,
    CoverPaletteDto? coverPalette,
    bool clearCoverPalette = false,
    MiniTrackPreviewDto? prevTrack,
    bool clearPrevTrack = false,
    MiniTrackPreviewDto? nextTrack,
    bool clearNextTrack = false,
    int? positionMs,
    int? durationMs,
    bool? isScrubbing,
    int? trackSwitchDirection,
    int? trackSwitchSeq,
  }) {
    return PlaybackViewState(
      generationId: generationId ?? this.generationId,
      status: status ?? this.status,
      playMode: playMode ?? this.playMode,
      isFavorite: isFavorite ?? this.isFavorite,
      volume: volume ?? this.volume,
      queueIndex: clearQueueIndex ? null : (queueIndex ?? this.queueIndex),
      track: clearTrack ? null : (track ?? this.track),
      coverPalette: clearCoverPalette
          ? null
          : (coverPalette ?? this.coverPalette),
      prevTrack: clearPrevTrack ? null : (prevTrack ?? this.prevTrack),
      nextTrack: clearNextTrack ? null : (nextTrack ?? this.nextTrack),
      positionMs: positionMs ?? this.positionMs,
      durationMs: durationMs ?? this.durationMs,
      isScrubbing: isScrubbing ?? this.isScrubbing,
      trackSwitchDirection:
          trackSwitchDirection ?? this.trackSwitchDirection,
      trackSwitchSeq: trackSwitchSeq ?? this.trackSwitchSeq,
    );
  }
}

/// Active playback queue state driven by Stream 4 (`QueueEvent`) with unlimited
/// paginated virtualization (supports 1k / 10k / 1M+ tracks with zero truncation)
/// and optimistic local reorder support.
@immutable
class QueueViewState {
  const QueueViewState({
    this.totalCount = 0,
    this.loadedItems = const {},
    this.currentIndex,
    required this.generationId,
  });

  factory QueueViewState.initial() => QueueViewState(generationId: BigInt.zero);

  final int totalCount;
  final Map<int, QueueItemDto> loadedItems;
  final int? currentIndex;
  final BigInt generationId;

  bool get isEmpty => totalCount == 0;
  bool get isNotEmpty => totalCount > 0;

  /// Returns the loaded [QueueItemDto] at [index], or `null` if that page is still fetching.
  QueueItemDto? itemAt(int index) => loadedItems[index];

  /// Ordered list of currently loaded items (full contiguous list for <=500 inline queues).
  List<QueueItemDto> get items {
    if (loadedItems.isEmpty) return const [];
    final keys = loadedItems.keys.toList()..sort();
    return [for (final k in keys) loadedItems[k]!];
  }

  QueueViewState copyWith({
    int? totalCount,
    Map<int, QueueItemDto>? loadedItems,
    int? currentIndex,
    bool clearCurrentIndex = false,
    BigInt? generationId,
  }) {
    return QueueViewState(
      totalCount: totalCount ?? this.totalCount,
      loadedItems: loadedItems ?? this.loadedItems,
      currentIndex: clearCurrentIndex
          ? null
          : (currentIndex ?? this.currentIndex),
      generationId: generationId ?? this.generationId,
    );
  }
}

/// Sleep timer countdown state driven by Stream 5 (`SleepTimerEvent`).
@immutable
class SleepTimerViewState {
  const SleepTimerViewState({
    this.active = false,
    this.remainingSec = 0,
    this.stopAfterCurrent = false,
  });

  final bool active;
  final int remainingSec;
  final bool stopAfterCurrent;
}

/// Library scan progress & selective scope invalidation revisions driven by Stream 6.
@immutable
class LibrarySyncState {
  const LibrarySyncState({
    this.scanning = false,
    this.activeJobId,
    this.fullRescan = false,
    this.scanned = 0,
    this.total = 0,
    this.currentFile = '',
    this.tracksRevision = 0,
    this.favoritesRevision = 0,
    this.rootsRevision = 0,
    this.playlistsRevision = 0,
  });

  final bool scanning;
  final BigInt? activeJobId;
  final bool fullRescan;
  final int scanned;
  final int total;
  final String currentFile;
  final int tracksRevision;
  final int favoritesRevision;
  final int rootsRevision;
  final int playlistsRevision;

  LibrarySyncState copyWith({
    bool? scanning,
    BigInt? activeJobId,
    bool clearJobId = false,
    bool? fullRescan,
    int? scanned,
    int? total,
    String? currentFile,
    int? tracksRevision,
    int? favoritesRevision,
    int? rootsRevision,
    int? playlistsRevision,
  }) {
    return LibrarySyncState(
      scanning: scanning ?? this.scanning,
      activeJobId: clearJobId ? null : (activeJobId ?? this.activeJobId),
      fullRescan: fullRescan ?? this.fullRescan,
      scanned: scanned ?? this.scanned,
      total: total ?? this.total,
      currentFile: currentFile ?? this.currentFile,
      tracksRevision: tracksRevision ?? this.tracksRevision,
      favoritesRevision: favoritesRevision ?? this.favoritesRevision,
      rootsRevision: rootsRevision ?? this.rootsRevision,
      playlistsRevision: playlistsRevision ?? this.playlistsRevision,
    );
  }
}

/// Toast overlay state driven by Stream 7 + local interactions.
@immutable
class ToastViewState {
  const ToastViewState({this.message, this.visible = false, this.seq = 0});

  final String? message;
  final bool visible;
  final int seq;
}

/// User-selectable foreground font contrast polarity (D17 / Settings UI).
enum FontDisplayMode {
  auto('auto'),
  light('light'),
  dark('dark');

  const FontDisplayMode(this.key);
  final String key;

  static FontDisplayMode fromKey(String? raw) {
    final normalized = raw?.trim().toLowerCase();
    return switch (normalized) {
      'light' => FontDisplayMode.light,
      'dark' => FontDisplayMode.dark,
      _ => FontDisplayMode.auto,
    };
  }
}

/// Player progress bar drag interaction mode (W37 / Settings UI).
enum ProgressDragMode {
  absolute('absolute'),
  relative('relative'),
  hybrid('hybrid');

  const ProgressDragMode(this.key);
  final String key;

  static ProgressDragMode fromKey(String? raw) {
    return switch (raw?.trim().toLowerCase()) {
      'absolute' => ProgressDragMode.absolute,
      'relative' => ProgressDragMode.relative,
      _ => ProgressDragMode.hybrid,
    };
  }
}

/// Player album cover horizontal swipe interaction mode (W38 / Settings UI).
enum CoverSwipeAction {
  lyrics('lyrics'),
  track('track');

  const CoverSwipeAction(this.key);
  final String key;

  static CoverSwipeAction fromKey(String? raw) {
    return switch (raw?.trim().toLowerCase()) {
      'track' => CoverSwipeAction.track,
      _ => CoverSwipeAction.lyrics,
    };
  }
}

/// Default advanced audio DSP options matching Rust runtime defaults.
const AudioAdvancedOptionsDto kDefaultAudioAdvancedOptions =
    AudioAdvancedOptionsDto(
      gaplessEnabled: true,
      fadeEnabled: false,
      fadeDurationMs: 250,
      bufferPreset: AudioBufferPresetDto.balanced,
      customBufferMs: 80,
      srcMode: AudioSrcModeDto.disabled,
      shuffleKeepCurrentFirst: false,
    );

/// Persisted UI preferences backed by SQLite `app_kv`.
@immutable
class UiPrefsState {
  const UiPrefsState({
    this.uiMode = WindChimeUiMode.fluid,
    this.agilePauseAmbientOnStop = true,
    this.accentColor = kWindChimeSakuraPink,
    this.accentFromCover = false,
    this.fontDisplayMode = FontDisplayMode.auto,
    this.progressDragMode = ProgressDragMode.hybrid,
    this.progressShowAudioInfo = true,
    this.tapCoverToggleLyrics = false,
    this.coverSwipeAction = CoverSwipeAction.lyrics,
    this.scanOnLaunch = false,
    this.audioOptions = kDefaultAudioAdvancedOptions,
    this.blurIntensity = 50.0,
    this.buttonHighlightEnabled = true,
    this.hapticEnabled = true,
    this.hapticStrength = WindChimeHaptics.defaultStrength,
    this.lyricsPriority = LyricsSourcePriorityDto.embeddedFirst,
    this.lyricsFontSize = 18.0,
    this.lyricsAnimSpeed = 1.0,
    this.lyricsLineStaggerMs = 35,
    this.tabs = defaultTabs,
    this.audioBackendPref = AudioBackendPreferenceDto.aAudio,
    this.onboardingDone = true,
    this.language = WindChimeLanguage.zh,
    this.sleepStopAfterCurrent = false,
    this.queueShuffleLocked = false,
    this.supportsAAudio = true,
    this.androidSdkInt = 34,
    this.hasAmplitudeControl = false,
    this.settingsAvatarPath,
  });

  static const List<LibraryTabEntry> defaultTabs = [
    LibraryTabEntry(id: LibraryTabId.all, enabled: true),
    LibraryTabEntry(id: LibraryTabId.folders, enabled: true),
    LibraryTabEntry(id: LibraryTabId.playlists, enabled: true),
    LibraryTabEntry(id: LibraryTabId.favorites, enabled: true),
    LibraryTabEntry(id: LibraryTabId.artists, enabled: true),
    LibraryTabEntry(id: LibraryTabId.albums, enabled: true),
    LibraryTabEntry(id: LibraryTabId.albumArtists, enabled: true),
    LibraryTabEntry(id: LibraryTabId.genres, enabled: true),
    LibraryTabEntry(id: LibraryTabId.hiRes, enabled: true),
    LibraryTabEntry(id: LibraryTabId.dsd, enabled: true),
  ];

  static const double minLyricsFontSize = 8.0;
  static const double maxLyricsFontSize = 32.0;
  static const double defaultLyricsFontSize = 18.0;
  static const double minLyricsAnimSpeed = 0.5;
  static const double maxLyricsAnimSpeed = 2.0;
  static const double defaultLyricsAnimSpeed = 1.0;
  static const int minLyricsLineStaggerMs = 0;
  static const int maxLyricsLineStaggerMs = 80;
  static const int defaultLyricsLineStaggerMs = 35;

  final WindChimeUiMode uiMode;
  final bool agilePauseAmbientOnStop;
  final Color accentColor;
  final bool accentFromCover;
  final FontDisplayMode fontDisplayMode;
  final ProgressDragMode progressDragMode;
  final bool progressShowAudioInfo;
  final bool tapCoverToggleLyrics;
  final CoverSwipeAction coverSwipeAction;
  final bool scanOnLaunch;
  final AudioAdvancedOptionsDto audioOptions;
  final double blurIntensity;
  final bool buttonHighlightEnabled;
  final bool hapticEnabled;
  final double hapticStrength;
  final LyricsSourcePriorityDto lyricsPriority;
  final double lyricsFontSize;
  final double lyricsAnimSpeed;
  final int lyricsLineStaggerMs;
  final List<LibraryTabEntry> tabs;
  final AudioBackendPreferenceDto audioBackendPref;
  final bool onboardingDone;
  final WindChimeLanguage language;
  final bool sleepStopAfterCurrent;
  final bool queueShuffleLocked;
  final bool supportsAAudio;
  final int androidSdkInt;
  final bool hasAmplitudeControl;
  final String? settingsAvatarPath;

  List<LibraryTabId> get visibleTabs =>
      tabs.where((t) => t.enabled).map((t) => t.id).toList(growable: false);

  UiPrefsState copyWith({
    WindChimeUiMode? uiMode,
    bool? agilePauseAmbientOnStop,
    Color? accentColor,
    bool? accentFromCover,
    FontDisplayMode? fontDisplayMode,
    ProgressDragMode? progressDragMode,
    bool? progressShowAudioInfo,
    bool? tapCoverToggleLyrics,
    CoverSwipeAction? coverSwipeAction,
    bool? scanOnLaunch,
    AudioAdvancedOptionsDto? audioOptions,
    double? blurIntensity,
    bool? buttonHighlightEnabled,
    bool? hapticEnabled,
    double? hapticStrength,
    LyricsSourcePriorityDto? lyricsPriority,
    double? lyricsFontSize,
    double? lyricsAnimSpeed,
    int? lyricsLineStaggerMs,
    List<LibraryTabEntry>? tabs,
    AudioBackendPreferenceDto? audioBackendPref,
    bool? onboardingDone,
    WindChimeLanguage? language,
    bool? sleepStopAfterCurrent,
    bool? queueShuffleLocked,
    bool? supportsAAudio,
    int? androidSdkInt,
    bool? hasAmplitudeControl,
    String? settingsAvatarPath,
    bool clearSettingsAvatarPath = false,
  }) {
    return UiPrefsState(
      uiMode: uiMode ?? this.uiMode,
      agilePauseAmbientOnStop:
          agilePauseAmbientOnStop ?? this.agilePauseAmbientOnStop,
      accentColor: accentColor ?? this.accentColor,
      accentFromCover: accentFromCover ?? this.accentFromCover,
      fontDisplayMode: fontDisplayMode ?? this.fontDisplayMode,
      progressDragMode: progressDragMode ?? this.progressDragMode,
      progressShowAudioInfo:
          progressShowAudioInfo ?? this.progressShowAudioInfo,
      tapCoverToggleLyrics: tapCoverToggleLyrics ?? this.tapCoverToggleLyrics,
      coverSwipeAction: coverSwipeAction ?? this.coverSwipeAction,
      scanOnLaunch: scanOnLaunch ?? this.scanOnLaunch,
      audioOptions: audioOptions ?? this.audioOptions,
      blurIntensity: blurIntensity ?? this.blurIntensity,
      buttonHighlightEnabled:
          buttonHighlightEnabled ?? this.buttonHighlightEnabled,
      hapticEnabled: hapticEnabled ?? this.hapticEnabled,
      hapticStrength: hapticStrength ?? this.hapticStrength,
      lyricsPriority: lyricsPriority ?? this.lyricsPriority,
      lyricsFontSize: lyricsFontSize ?? this.lyricsFontSize,
      lyricsAnimSpeed: lyricsAnimSpeed ?? this.lyricsAnimSpeed,
      lyricsLineStaggerMs: lyricsLineStaggerMs ?? this.lyricsLineStaggerMs,
      tabs: tabs ?? this.tabs,
      audioBackendPref: audioBackendPref ?? this.audioBackendPref,
      onboardingDone: onboardingDone ?? this.onboardingDone,
      language: language ?? this.language,
      sleepStopAfterCurrent:
          sleepStopAfterCurrent ?? this.sleepStopAfterCurrent,
      queueShuffleLocked: queueShuffleLocked ?? this.queueShuffleLocked,
      supportsAAudio: supportsAAudio ?? this.supportsAAudio,
      androidSdkInt: androidSdkInt ?? this.androidSdkInt,
      hasAmplitudeControl: hasAmplitudeControl ?? this.hasAmplitudeControl,
      settingsAvatarPath: clearSettingsAvatarPath
          ? null
          : (settingsAvatarPath ?? this.settingsAvatarPath),
    );
  }
}

// ---------------------------------------------------------------------------
// Riverpod 3 Notifiers & Providers
// ---------------------------------------------------------------------------

class EngineBootstrapNotifier extends Notifier<EngineBootstrapState> {
  @override
  EngineBootstrapState build() => const EngineBootstrapState();

  void setReady(EngineInitReportDto report, AudioDiagnosticsDto? diag) {
    state = state.copyWith(ready: true, report: report, diagnostics: diag);
  }

  void setDiagnostics(AudioDiagnosticsDto diag) {
    state = state.copyWith(diagnostics: diag);
  }

  void setError(String error) {
    state = state.copyWith(ready: false, error: error);
  }
}

final engineBootstrapProvider =
    NotifierProvider<EngineBootstrapNotifier, EngineBootstrapState>(
      EngineBootstrapNotifier.new,
    );

class PlaybackNotifier extends Notifier<PlaybackViewState> {
  int? _pendingSwitchDir;
  DateTime? _pendingSwitchAt;

  @override
  PlaybackViewState build() {
    _pendingSwitchDir = null;
    _pendingSwitchAt = null;
    return PlaybackViewState.initial();
  }

  /// Hints the intentional track transition direction (`+1` Next, `-1` Prev) right before
  /// invoking Rust `nextTrack()` / `prevTrack()` so lyrics roll in the authentic direction
  /// even across wrap-around or shuffle jumps.
  void hintTrackSwitchDirection(int direction) {
    _pendingSwitchDir = direction < 0 ? -1 : 1;
    _pendingSwitchAt = DateTime.now();
  }

  void applyPlaybackState(PlaybackStateEvent ev) {
    if (ev.generationId < state.generationId) return;
    state = state.copyWith(
      generationId: ev.generationId,
      status: ev.status,
      playMode: ev.playMode,
      isFavorite: ev.isFavorite,
      volume: ev.volume,
    );
  }

  void applyNowPlaying(NowPlayingEvent ev) {
    if (ev.generationId < state.generationId) return;
    final dur = ev.track?.durationMs.toInt() ?? 0;
    final bool trackChanged =
        ev.track != null &&
        state.track != null &&
        ev.track!.id != state.track!.id;
    int switchDir = state.trackSwitchDirection;
    int switchSeq = state.trackSwitchSeq;
    if (trackChanged) {
      final hasFreshHint =
          _pendingSwitchDir != null &&
          _pendingSwitchAt != null &&
          DateTime.now().difference(_pendingSwitchAt!) <
              const Duration(milliseconds: 1500);
      if (hasFreshHint) {
        switchDir = _pendingSwitchDir!;
      } else if (ev.queueIndex != null && state.queueIndex != null) {
        switchDir = ev.queueIndex! < state.queueIndex! ? -1 : 1;
      } else {
        switchDir = 1;
      }
      _pendingSwitchDir = null;
      _pendingSwitchAt = null;
      switchSeq += 1;
    }
    state = state.copyWith(
      generationId: ev.generationId,
      queueIndex: ev.queueIndex,
      clearQueueIndex: ev.queueIndex == null,
      track: ev.track,
      clearTrack: ev.track == null,
      coverPalette: ev.coverPalette,
      clearCoverPalette: ev.coverPalette == null,
      prevTrack: ev.prevTrack,
      clearPrevTrack: ev.prevTrack == null,
      nextTrack: ev.nextTrack,
      clearNextTrack: ev.nextTrack == null,
      isFavorite: ev.track?.isFavorite ?? state.isFavorite,
      durationMs: dur > 0 ? dur : (ev.track == null ? 0 : state.durationMs),
      positionMs: ev.track == null ? 0 : state.positionMs,
      trackSwitchDirection: switchDir,
      trackSwitchSeq: switchSeq,
    );
  }

  void applyPosition(PositionEvent ev) {
    if (state.isScrubbing) return;
    if (ev.generationId < state.generationId) return;
    ref.read(playbackPositionProvider.notifier).applyPosition(ev);
    state = state.copyWith(
      generationId: ev.generationId,
      positionMs: ev.positionMs.toInt(),
      durationMs: ev.durationMs.toInt() > 0
          ? ev.durationMs.toInt()
          : state.durationMs,
    );
  }

  void setScrubbing(bool scrubbing, {int? previewPositionMs}) {
    ref
        .read(playbackPositionProvider.notifier)
        .setScrubbing(scrubbing, previewPositionMs: previewPositionMs);
    state = state.copyWith(
      isScrubbing: scrubbing,
      positionMs: previewPositionMs ?? state.positionMs,
    );
  }

  void setFavoriteOptimistic(bool isFav) {
    state = state.copyWith(isFavorite: isFav);
  }
}

final playbackProvider =
    NotifierProvider<PlaybackNotifier, PlaybackViewState>(PlaybackNotifier.new);

class PlaybackPositionNotifier extends Notifier<PlaybackPositionState> {
  int? _lastTrackId;

  @override
  PlaybackPositionState build() {
    _lastTrackId = null;
    return PlaybackPositionState.initial();
  }

  void applyPosition(PositionEvent ev) {
    if (state.isScrubbing) return;
    if (ev.generationId < state.generationId) return;
    final nextPos = ev.positionMs.toInt();
    final nextDur = ev.durationMs.toInt() > 0
        ? ev.durationMs.toInt()
        : state.durationMs;
    if (nextPos == state.positionMs &&
        nextDur == state.durationMs &&
        ev.generationId == state.generationId) {
      return;
    }
    state = state.copyWith(
      generationId: ev.generationId,
      positionMs: nextPos,
      durationMs: nextDur,
    );
  }

  void applyTrackChanged({
    required BigInt generationId,
    required int durationMs,
    required bool clearTrack,
    int? trackId,
  }) {
    if (generationId < state.generationId) return;
    // Preserve cold-start restored position when `PositionEvent` and `NowPlayingEvent`
    // arrive with the exact same generation_id, and preserve current playback position
    // when queue metadata refreshes (e.g. `shuffle_queue`) emit a higher generation_id
    // for the exact same playing track!
    final bool sameTrack =
        _lastTrackId != null && trackId != null && trackId == _lastTrackId;
    final bool trackSwitched =
        _lastTrackId != null && trackId != null && trackId != _lastTrackId;
    final bool resetPos =
        clearTrack ||
        trackSwitched ||
        (!sameTrack && generationId > state.generationId);
    _lastTrackId = clearTrack ? null : trackId;
    state = state.copyWith(
      generationId: generationId,
      positionMs: resetPos ? 0 : state.positionMs,
      durationMs: clearTrack
          ? 0
          : (durationMs > 0 ? durationMs : state.durationMs),
      isScrubbing: false,
    );
  }

  void setScrubbing(bool scrubbing, {int? previewPositionMs}) {
    state = state.copyWith(
      isScrubbing: scrubbing,
      positionMs: previewPositionMs ?? state.positionMs,
    );
  }

  /// Atomically commits a completed seek with its returned [generationId] so any in-flight
  /// pre-seek `PositionEvent` from an older generation is strictly dropped (zero bounce!).
  void commitSeek({
    required int positionMs,
    required BigInt generationId,
  }) {
    final nextGen = generationId > state.generationId
        ? generationId
        : state.generationId;
    state = state.copyWith(
      generationId: nextGen,
      positionMs: positionMs,
      isScrubbing: false,
    );
  }
}

final playbackPositionProvider =
    NotifierProvider<PlaybackPositionNotifier, PlaybackPositionState>(
      PlaybackPositionNotifier.new,
    );

class QueueNotifier extends Notifier<QueueViewState> {
  static const int _pageSize = 100;
  static const int _maxCachedItems = 2400;

  /// FIFO queue of optimistic `(from, to)` swaps already applied locally to `state.loadedItems`
  /// so Rust's matching `QueueEvent.reordered` confirmation does NOT swap them a second time!
  final List<(int, int)> _pendingOptimisticReorders = [];
  /// FIFO queue of optimistic removals already applied locally so Rust's matching `QueueEvent.removed`
  /// confirmation does NOT double-delete and preserves smooth FLIP animations on remaining rows.
  final List<int> _pendingOptimisticRemovals = [];
  final Set<int> _inflightPageStarts = <int>{};

  @override
  QueueViewState build() {
    _pendingOptimisticReorders.clear();
    _pendingOptimisticRemovals.clear();
    _inflightPageStarts.clear();
    return QueueViewState.initial();
  }

  /// Syncs `currentIndex` immediately when `NowPlayingEvent` arrives from next/prev/gapless
  /// without waiting for a full queue snapshot rebuild.
  void syncCurrentIndex(int? currentIndex, BigInt generationId) {
    if (generationId < state.generationId) return;
    if (state.currentIndex == currentIndex &&
        state.generationId == generationId) {
      return;
    }
    state = QueueViewState(
      totalCount: state.totalCount,
      loadedItems: state.loadedItems,
      currentIndex: currentIndex,
      generationId: generationId,
    );
    if (currentIndex != null &&
        currentIndex >= 0 &&
        currentIndex < state.totalCount &&
        !state.loadedItems.containsKey(currentIndex)) {
      ensureIndexLoaded(currentIndex);
    }
  }

  void applyQueueEvent(QueueEvent ev) {
    ev.when(
      snapshot: (items, totalCount, currentIndex, generationId) {
        if (generationId < state.generationId) return;
        _pendingOptimisticReorders.clear();
        _pendingOptimisticRemovals.clear();
        _inflightPageStarts.clear();
        final resolvedTotal = totalCount > 0 ? totalCount : items.length;
        final map = <int, QueueItemDto>{};
        for (int i = 0; i < items.length; i++) {
          map[i] = items[i];
        }
        state = QueueViewState(
          totalCount: resolvedTotal,
          loadedItems: Map<int, QueueItemDto>.unmodifiable(map),
          currentIndex: currentIndex,
          generationId: generationId,
        );
        if (items.isEmpty && resolvedTotal > 0) {
          unawaited(prefetchAround(currentIndex ?? 0));
        }
      },
      reordered: (fromIndex, toIndex, currentIndex, generationId) {
        if (generationId < state.generationId) return;
        // Consume matching optimistic swap without double-applying the move!
        if (_pendingOptimisticReorders.isNotEmpty &&
            _pendingOptimisticReorders.first == (fromIndex, toIndex)) {
          _pendingOptimisticReorders.removeAt(0);
          state = QueueViewState(
            totalCount: state.totalCount,
            loadedItems: state.loadedItems,
            currentIndex: currentIndex,
            generationId: generationId,
          );
          return;
        }
        _pendingOptimisticReorders.clear();
        final next = _shiftMapForReorder(state.loadedItems, fromIndex, toIndex);
        state = QueueViewState(
          totalCount: state.totalCount,
          loadedItems: Map<int, QueueItemDto>.unmodifiable(next),
          currentIndex: currentIndex,
          generationId: generationId,
        );
      },
      removed: (index, currentIndex, generationId) {
        if (generationId < state.generationId) return;
        _pendingOptimisticReorders.clear();
        if (_pendingOptimisticRemovals.isNotEmpty &&
            _pendingOptimisticRemovals.first == index) {
          _pendingOptimisticRemovals.removeAt(0);
          state = QueueViewState(
            totalCount: state.totalCount,
            loadedItems: state.loadedItems,
            currentIndex: currentIndex,
            generationId: generationId,
          );
          if (state.totalCount > 0 &&
              currentIndex != null &&
              !state.loadedItems.containsKey(currentIndex)) {
            ensureIndexLoaded(currentIndex);
          }
          return;
        }
        _pendingOptimisticRemovals.clear();
        final next = <int, QueueItemDto>{};
        state.loadedItems.forEach((k, v) {
          if (k < index) {
            next[k] = v;
          } else if (k > index) {
            next[k - 1] = v;
          }
        });
        final nextTotal = (state.totalCount - 1).clamp(0, 1 << 30);
        state = QueueViewState(
          totalCount: nextTotal,
          loadedItems: Map<int, QueueItemDto>.unmodifiable(next),
          currentIndex: currentIndex,
          generationId: generationId,
        );
        if (nextTotal > 0 &&
            currentIndex != null &&
            !next.containsKey(currentIndex)) {
          ensureIndexLoaded(currentIndex);
        }
      },
      cleared: (generationId) {
        if (generationId < state.generationId) return;
        _pendingOptimisticReorders.clear();
        _pendingOptimisticRemovals.clear();
        _inflightPageStarts.clear();
        state = QueueViewState(
          totalCount: 0,
          loadedItems: const {},
          currentIndex: null,
          generationId: generationId,
        );
      },
    );
  }

  /// Ensures the page containing [index] (and adjacent lookahead page near boundaries)
  /// is loaded from Rust SQLite for arbitrarily large queues (1k / 10k / 1M+ tracks).
  void ensureIndexLoaded(int index) {
    if (index < 0 || index >= state.totalCount) return;
    final pageStart = (index ~/ _pageSize) * _pageSize;
    unawaited(_fetchPage(pageStart, focusIndex: index));
    final offsetInPage = index - pageStart;
    if (offsetInPage < 25 && pageStart >= _pageSize) {
      unawaited(_fetchPage(pageStart - _pageSize, focusIndex: index));
    } else if (offsetInPage >= _pageSize - 25 &&
        pageStart + _pageSize < state.totalCount) {
      unawaited(_fetchPage(pageStart + _pageSize, focusIndex: index));
    }
  }

  /// Prefetches a bidirectional window around [centerIndex] so jumping to the middle
  /// of a huge playlist renders smoothly above and below with zero truncation.
  Future<void> prefetchAround(int centerIndex) async {
    if (state.totalCount <= 0) return;
    final clamped = centerIndex.clamp(0, state.totalCount - 1);
    final pageStart = (clamped ~/ _pageSize) * _pageSize;
    final starts = <int>[pageStart];
    if (pageStart >= _pageSize) {
      starts.add(pageStart - _pageSize);
    }
    if (pageStart + _pageSize < state.totalCount) {
      starts.add(pageStart + _pageSize);
    }
    await Future.wait([
      for (final start in starts) _fetchPage(start, focusIndex: clamped),
    ]);
  }

  Future<void> _fetchPage(int pageStart, {required int focusIndex}) async {
    if (pageStart < 0 || pageStart >= state.totalCount) return;
    if (!_inflightPageStarts.add(pageStart)) return;
    final reqGen = state.generationId;
    try {
      final page = await rust_pb.queryQueuePage(
        offset: pageStart,
        limit: _pageSize,
      );
      if (page.generationId < state.generationId) return;
      final baseMap = page.generationId > reqGen
          ? <int, QueueItemDto>{}
          : Map<int, QueueItemDto>.of(state.loadedItems);
      for (int i = 0; i < page.items.length; i++) {
        baseMap[page.offset + i] = page.items[i];
      }
      if (baseMap.length > _maxCachedItems) {
        final cur = page.currentIndex ?? state.currentIndex ?? focusIndex;
        final keys = baseMap.keys.toList()
          ..sort((a, b) {
            final da = (a - focusIndex).abs().clamp(0, (a - cur).abs());
            final db = (b - focusIndex).abs().clamp(0, (b - cur).abs());
            return db.compareTo(da);
          });
        final removeCount = baseMap.length - _maxCachedItems;
        for (int i = 0; i < removeCount; i++) {
          baseMap.remove(keys[i]);
        }
      }
      state = QueueViewState(
        totalCount: page.totalCount,
        loadedItems: Map<int, QueueItemDto>.unmodifiable(baseMap),
        currentIndex: page.currentIndex ?? state.currentIndex,
        generationId: page.generationId,
      );
    } catch (_) {
      // Safe fallback in widget tests without live Rust runtime
    } finally {
      _inflightPageStarts.remove(pageStart);
    }
  }

  /// Optimistic local reorder preventing visual flicker while Rust confirms.
  void reorderOptimistic(int fromIndex, int toIndex) {
    if (fromIndex < 0 ||
        fromIndex >= state.totalCount ||
        toIndex < 0 ||
        toIndex >= state.totalCount ||
        fromIndex == toIndex) {
      return;
    }
    _pendingOptimisticReorders.add((fromIndex, toIndex));
    final next = _shiftMapForReorder(state.loadedItems, fromIndex, toIndex);

    int? cur = state.currentIndex;
    if (cur != null) {
      if (cur == fromIndex) {
        cur = toIndex;
      } else if (fromIndex < cur && toIndex >= cur) {
        cur -= 1;
      } else if (fromIndex > cur && toIndex <= cur) {
        cur += 1;
      }
    }
    state = state.copyWith(
      loadedItems: Map<int, QueueItemDto>.unmodifiable(next),
      currentIndex: cur,
    );
  }

  /// Optimistic local removal shifting all subsequent indices synchronously so rows
  /// below glide smoothly upward via FLIP animations before Rust confirms.
  void removeOptimistic(int index) {
    if (index < 0 || index >= state.totalCount) return;
    _pendingOptimisticRemovals.add(index);
    final next = <int, QueueItemDto>{};
    state.loadedItems.forEach((k, v) {
      if (k < index) {
        next[k] = v;
      } else if (k > index) {
        next[k - 1] = v;
      }
    });
    final nextTotal = (state.totalCount - 1).clamp(0, 1 << 30);
    int? cur = state.currentIndex;
    bool clearCur = false;
    if (nextTotal == 0) {
      cur = null;
      clearCur = true;
    } else if (cur != null) {
      if (cur > index) {
        cur -= 1;
      } else if (cur >= nextTotal) {
        cur = nextTotal - 1;
      }
    }
    state = state.copyWith(
      totalCount: nextTotal,
      loadedItems: Map<int, QueueItemDto>.unmodifiable(next),
      currentIndex: cur,
      clearCurrentIndex: clearCur,
    );
  }

  static Map<int, QueueItemDto> _shiftMapForReorder(
    Map<int, QueueItemDto> src,
    int fromIndex,
    int toIndex,
  ) {
    if (fromIndex == toIndex) return Map<int, QueueItemDto>.of(src);
    final next = <int, QueueItemDto>{};
    src.forEach((k, v) {
      int dst = k;
      if (k == fromIndex) {
        dst = toIndex;
      } else if (fromIndex < toIndex && k > fromIndex && k <= toIndex) {
        dst = k - 1;
      } else if (fromIndex > toIndex && k >= toIndex && k < fromIndex) {
        dst = k + 1;
      }
      next[dst] = v;
    });
    return next;
  }
}

final queueProvider = NotifierProvider<QueueNotifier, QueueViewState>(
  QueueNotifier.new,
);

class SleepTimerNotifier extends Notifier<SleepTimerViewState> {
  @override
  SleepTimerViewState build() => const SleepTimerViewState();

  void applyEvent(SleepTimerEvent ev) {
    state = SleepTimerViewState(
      active: ev.active,
      remainingSec: ev.remainingSec,
      stopAfterCurrent: ev.stopAfterCurrent,
    );
  }
}

final sleepTimerProvider =
    NotifierProvider<SleepTimerNotifier, SleepTimerViewState>(
      SleepTimerNotifier.new,
    );

class LibrarySyncNotifier extends Notifier<LibrarySyncState> {
  @override
  LibrarySyncState build() => const LibrarySyncState();

  void applyEvent(LibraryEvent ev) {
    ev.when(
      scanStarted: (jobId, fullRescan) {
        state = state.copyWith(
          scanning: true,
          activeJobId: jobId,
          fullRescan: fullRescan,
          scanned: 0,
          total: 0,
          currentFile: '',
        );
      },
      scanProgress: (jobId, scanned, total, currentFile) {
        state = state.copyWith(
          scanning: true,
          activeJobId: jobId,
          scanned: scanned,
          total: total,
          currentFile: currentFile,
        );
      },
      scanCompleted: (jobId, added, updated, removed, skipped, durationMs) {
        state = state.copyWith(
          scanning: false,
          clearJobId: true,
          tracksRevision: state.tracksRevision + 1,
          playlistsRevision: state.playlistsRevision + 1,
        );
      },
      scanCancelled: (jobId) {
        state = state.copyWith(scanning: false, clearJobId: true);
      },
      libraryUpdated: (changedScopes) {
        var tracksRev = state.tracksRevision;
        var favRev = state.favoritesRevision;
        var rootsRev = state.rootsRevision;
        var plRev = state.playlistsRevision;
        for (final scope in changedScopes) {
          switch (scope) {
            case LibraryScopeDto.tracks:
              tracksRev++;
              break;
            case LibraryScopeDto.favorites:
              favRev++;
              break;
            case LibraryScopeDto.roots:
              rootsRev++;
              break;
            case LibraryScopeDto.playlists:
              plRev++;
              break;
            case LibraryScopeDto.settings:
              break;
          }
        }
        state = state.copyWith(
          tracksRevision: tracksRev,
          favoritesRevision: favRev,
          rootsRevision: rootsRev,
          playlistsRevision: plRev,
        );
      },
    );
  }
}

final librarySyncProvider =
    NotifierProvider<LibrarySyncNotifier, LibrarySyncState>(
      LibrarySyncNotifier.new,
    );

class ToastNotifier extends Notifier<ToastViewState> {
  Timer? _hideTimer;

  @override
  ToastViewState build() {
    ref.onDispose(() => _hideTimer?.cancel());
    return const ToastViewState();
  }

  void show(
    String message, {
    Duration duration = const Duration(milliseconds: 2200),
  }) {
    if (message.trim().isEmpty) return;
    _hideTimer?.cancel();
    final nextSeq = state.seq + 1;
    state = ToastViewState(message: message, visible: true, seq: nextSeq);
    _hideTimer = Timer(duration, () {
      if (state.seq == nextSeq) {
        state = ToastViewState(
          message: state.message,
          visible: false,
          seq: nextSeq,
        );
      }
    });
  }
}

final toastProvider = NotifierProvider<ToastNotifier, ToastViewState>(
  ToastNotifier.new,
);

class UiPrefsNotifier extends Notifier<UiPrefsState> {
  @override
  UiPrefsState build() {
    const initial = UiPrefsState();
    WindChimeHaptics.configure(
      enabled: initial.hapticEnabled,
      strength: initial.hapticStrength,
    );
    return initial;
  }

  /// Applies runtime Android SDK capabilities; locks backend to OpenSL ES on Android 7 (API < 26).
  void setDeviceCapabilities(DeviceCapabilities caps) {
    state = state.copyWith(
      supportsAAudio: caps.supportsAAudio,
      androidSdkInt: caps.sdkInt,
      hasAmplitudeControl: caps.hasAmplitudeControl,
      audioBackendPref: caps.supportsAAudio
          ? state.audioBackendPref
          : AudioBackendPreferenceDto.openSlEs,
    );
  }

  void hydrateFromSettings(List<SettingEntryDto> entries) {
    WindChimeUiMode uiMode = state.uiMode;
    bool agilePauseAmbientOnStop = state.agilePauseAmbientOnStop;
    Color accent = state.accentColor;
    bool accentFromCover = state.accentFromCover;
    FontDisplayMode fontDisplayMode = state.fontDisplayMode;
    ProgressDragMode progressDragMode = state.progressDragMode;
    bool progressShowAudioInfo = state.progressShowAudioInfo;
    bool tapCoverToggleLyrics = state.tapCoverToggleLyrics;
    CoverSwipeAction coverSwipeAction = state.coverSwipeAction;
    bool scanOnLaunch = state.scanOnLaunch;
    double blur = state.blurIntensity;
    bool highlight = state.buttonHighlightEnabled;
    bool hapticEnabled = state.hapticEnabled;
    double hapticStrength = state.hapticStrength;
    LyricsSourcePriorityDto lyricsPriority = state.lyricsPriority;
    double lyricsFontSize = state.lyricsFontSize;
    double lyricsAnimSpeed = state.lyricsAnimSpeed;
    int lyricsLineStaggerMs = state.lyricsLineStaggerMs;
    List<LibraryTabEntry> tabs = state.tabs;
    AudioBackendPreferenceDto backend = state.audioBackendPref;
    bool onboardingDone = false;
    WindChimeLanguage language = state.language;
    bool sleepStopAfterCurrent = state.sleepStopAfterCurrent;
    bool queueShuffleLocked = state.queueShuffleLocked;
    String? settingsAvatarPath = state.settingsAvatarPath;

    for (final entry in entries) {
      switch (entry.key) {
        case 'ui.theme_mode':
          uiMode = WindChimeUiMode.fromKey(entry.value);
          break;
        case 'ui.agile_pause_ambient_on_stop':
          agilePauseAmbientOnStop =
              entry.value != 'false' && entry.value != '0';
          break;
        case 'ui.active_color':
        case 'active_color':
          final parsed = _parseHexColor(entry.value);
          if (parsed != null) accent = parsed;
          break;
        case 'ui.accent_from_cover':
          accentFromCover = entry.value == 'true' || entry.value == '1';
          break;
        case 'ui.font_display_mode':
          fontDisplayMode = FontDisplayMode.fromKey(entry.value);
          break;
        case 'player.progress_drag_mode':
          progressDragMode = ProgressDragMode.fromKey(entry.value);
          break;
        case 'player.progress_show_audio_info':
          progressShowAudioInfo = entry.value == 'true' || entry.value == '1';
          break;
        case 'player.tap_cover_toggle_lyrics':
          tapCoverToggleLyrics = entry.value == 'true' || entry.value == '1';
          break;
        case 'player.cover_swipe_action':
          coverSwipeAction = CoverSwipeAction.fromKey(entry.value);
          break;
        case 'library.scan_on_launch':
          scanOnLaunch = entry.value == 'true' || entry.value == '1';
          break;
        case 'ui.blur_intensity':
        case 'blur':
          final parsed = double.tryParse(entry.value);
          if (parsed != null) blur = parsed.clamp(0.0, 50.0);
          break;
        case 'ui.button_highlight':
        case 'highlight':
          highlight = entry.value == 'true' || entry.value == '1';
          break;
        case 'ui.haptic_enabled':
          hapticEnabled = entry.value == 'true' || entry.value == '1';
          break;
        case 'ui.haptic_strength':
          final parsed = double.tryParse(entry.value);
          if (parsed != null) {
            final normalized = parsed > 1.0 ? parsed / 100.0 : parsed;
            hapticStrength = normalized.clamp(
              WindChimeHaptics.minStrength,
              WindChimeHaptics.maxStrength,
            );
          }
          break;
        case 'ui.lyrics_priority':
          lyricsPriority = entry.value.trim().toLowerCase() == 'lrc'
              ? LyricsSourcePriorityDto.lrcFirst
              : LyricsSourcePriorityDto.embeddedFirst;
          break;
        case 'ui.lyrics_font_size':
          final parsed = double.tryParse(entry.value);
          if (parsed != null) {
            lyricsFontSize = parsed.clamp(
              UiPrefsState.minLyricsFontSize,
              UiPrefsState.maxLyricsFontSize,
            );
          }
          break;
        case 'ui.lyrics_anim_speed':
          final parsed = double.tryParse(entry.value);
          if (parsed != null) {
            lyricsAnimSpeed = parsed.clamp(
              UiPrefsState.minLyricsAnimSpeed,
              UiPrefsState.maxLyricsAnimSpeed,
            );
          }
          break;
        case 'ui.lyrics_line_stagger_ms':
          final parsed = int.tryParse(entry.value);
          if (parsed != null) {
            lyricsLineStaggerMs = parsed.clamp(
              UiPrefsState.minLyricsLineStaggerMs,
              UiPrefsState.maxLyricsLineStaggerMs,
            );
          }
          break;
        case 'ui.library_tabs':
          final parsed = _parseTabsConfig(entry.value);
          if (parsed != null) tabs = parsed;
          break;
        case 'audio.backend_preference':
        case 'audio.backend_pref':
          backend = _parseBackendPref(entry.value);
          break;
        case 'app.onboarding_done':
          onboardingDone = entry.value == 'true' || entry.value == '1';
          break;
        case 'ui.language':
          language = WindChimeLanguage.fromCode(entry.value);
          break;
        case 'sleep.stop_after_current':
          sleepStopAfterCurrent = entry.value == 'true' || entry.value == '1';
          break;
        case 'queue.shuffle_lock':
          queueShuffleLocked = entry.value == 'true' || entry.value == '1';
          break;
        case 'ui.settings_avatar_path':
          final trimmed = entry.value.trim();
          settingsAvatarPath = trimmed.isEmpty ? null : trimmed;
          break;
      }
    }

    if (!state.supportsAAudio) {
      backend = AudioBackendPreferenceDto.openSlEs;
    }

    WindChimeHaptics.configure(
      enabled: hapticEnabled,
      strength: hapticStrength,
    );

    state = state.copyWith(
      uiMode: uiMode,
      agilePauseAmbientOnStop: agilePauseAmbientOnStop,
      accentColor: accent,
      accentFromCover: accentFromCover,
      fontDisplayMode: fontDisplayMode,
      progressDragMode: progressDragMode,
      progressShowAudioInfo: progressShowAudioInfo,
      tapCoverToggleLyrics: tapCoverToggleLyrics,
      coverSwipeAction: coverSwipeAction,
      scanOnLaunch: scanOnLaunch,
      blurIntensity: blur,
      buttonHighlightEnabled: highlight,
      hapticEnabled: hapticEnabled,
      hapticStrength: hapticStrength,
      lyricsPriority: lyricsPriority,
      lyricsFontSize: lyricsFontSize,
      lyricsAnimSpeed: lyricsAnimSpeed,
      lyricsLineStaggerMs: lyricsLineStaggerMs,
      tabs: tabs,
      audioBackendPref: backend,
      onboardingDone: onboardingDone,
      language: language,
      sleepStopAfterCurrent: sleepStopAfterCurrent,
      queueShuffleLocked: queueShuffleLocked,
      settingsAvatarPath: settingsAvatarPath,
      clearSettingsAvatarPath: settingsAvatarPath == null,
    );
  }

  Future<void> setUiMode(WindChimeUiMode mode) async {
    if (state.uiMode == mode) return;
    state = state.copyWith(uiMode: mode);
    await _persistSetting('ui.theme_mode', mode.key);
  }

  Future<void> setAgilePauseAmbientOnStop(bool enabled) async {
    if (state.agilePauseAmbientOnStop == enabled) return;
    state = state.copyWith(agilePauseAmbientOnStop: enabled);
    await _persistSetting(
      'ui.agile_pause_ambient_on_stop',
      enabled ? 'true' : 'false',
    );
  }

  Future<void> setSleepStopAfterCurrent(bool enabled) async {
    if (state.sleepStopAfterCurrent == enabled) return;
    state = state.copyWith(sleepStopAfterCurrent: enabled);
    await _persistSetting(
      'sleep.stop_after_current',
      enabled ? 'true' : 'false',
    );
  }

  Future<void> setQueueShuffleLock(bool enabled) async {
    if (state.queueShuffleLocked == enabled) return;
    state = state.copyWith(queueShuffleLocked: enabled);
    try {
      await rust_pb.setShuffleLock(enabled: enabled);
    } catch (_) {
      // Safe fallback in widget tests without live Rust runtime
    }
  }

  Future<void> setLanguage(WindChimeLanguage language) async {
    if (state.language == language) return;
    state = state.copyWith(language: language);
    await _persistSetting('ui.language', language.code);
  }

  Future<void> setSettingsAvatarPath(String? path) async {
    final trimmed = path?.trim();
    final effective = (trimmed == null || trimmed.isEmpty) ? null : trimmed;
    state = state.copyWith(
      settingsAvatarPath: effective,
      clearSettingsAvatarPath: effective == null,
    );
    await _persistSetting('ui.settings_avatar_path', effective ?? '');
  }

  /// Resets all UI preferences back to fresh-install defaults (Sakura Pink, 50px blur, zh, AAudio/OpenSL ES).
  void resetToDefaults({bool showOnboarding = false}) {
    final next = UiPrefsState(
      onboardingDone: !showOnboarding,
      supportsAAudio: state.supportsAAudio,
      androidSdkInt: state.androidSdkInt,
      hasAmplitudeControl: state.hasAmplitudeControl,
      audioBackendPref: state.supportsAAudio
          ? AudioBackendPreferenceDto.aAudio
          : AudioBackendPreferenceDto.openSlEs,
    );
    WindChimeHaptics.configure(
      enabled: next.hapticEnabled,
      strength: next.hapticStrength,
    );
    state = next;
  }

  Future<void> setHapticEnabled(bool enabled) async {
    WindChimeHaptics.configure(enabled: enabled);
    state = state.copyWith(hapticEnabled: enabled);
    if (enabled) {
      WindChimeHaptics.tap();
    }
    await _persistSetting('ui.haptic_enabled', enabled ? 'true' : 'false');
  }

  void setHapticStrengthPreview(double strength) {
    final clamped = strength.clamp(
      WindChimeHaptics.minStrength,
      WindChimeHaptics.maxStrength,
    );
    WindChimeHaptics.configure(strength: clamped);
    state = state.copyWith(hapticStrength: clamped);
  }

  Future<void> commitHapticStrength(double strength) async {
    final clamped = strength.clamp(
      WindChimeHaptics.minStrength,
      WindChimeHaptics.maxStrength,
    );
    WindChimeHaptics.configure(strength: clamped);
    state = state.copyWith(hapticStrength: clamped);
    await _persistSetting(
      'ui.haptic_strength',
      (clamped * 100).round().toString(),
    );
  }

  Future<void> setLyricsPriority(LyricsSourcePriorityDto priority) async {
    if (state.lyricsPriority == priority) return;
    state = state.copyWith(lyricsPriority: priority);
    final activeTrackId = ref.read(playbackProvider).track?.id;
    if (activeTrackId != null) {
      unawaited(
        ref.read(trackLyricsProvider.notifier).loadForTrack(
              activeTrackId,
              priority,
              forceReload: true,
            ),
      );
    }
    await _persistSetting(
      'ui.lyrics_priority',
      priority == LyricsSourcePriorityDto.lrcFirst ? 'lrc' : 'embedded',
    );
  }

  Future<void> setLyricsFontSize(double size) async {
    final clamped = size.clamp(
      UiPrefsState.minLyricsFontSize,
      UiPrefsState.maxLyricsFontSize,
    );
    if ((state.lyricsFontSize - clamped).abs() < 0.01) return;
    state = state.copyWith(lyricsFontSize: clamped);
    await _persistSetting('ui.lyrics_font_size', clamped.toStringAsFixed(0));
  }

  Future<void> setLyricsAnimSpeed(double speed) async {
    final clamped = (speed.clamp(
      UiPrefsState.minLyricsAnimSpeed,
      UiPrefsState.maxLyricsAnimSpeed,
    ) * 10.0).round() / 10.0;
    if ((state.lyricsAnimSpeed - clamped).abs() < 0.01) return;
    state = state.copyWith(lyricsAnimSpeed: clamped);
    await _persistSetting('ui.lyrics_anim_speed', clamped.toStringAsFixed(1));
  }

  Future<void> setLyricsLineStaggerMs(int ms) async {
    final clamped = ms.clamp(
      UiPrefsState.minLyricsLineStaggerMs,
      UiPrefsState.maxLyricsLineStaggerMs,
    );
    if (state.lyricsLineStaggerMs == clamped) return;
    state = state.copyWith(lyricsLineStaggerMs: clamped);
    await _persistSetting('ui.lyrics_line_stagger_ms', '$clamped');
  }

  Future<void> markOnboardingDone() async {
    state = state.copyWith(onboardingDone: true);
    await _persistSetting('app.onboarding_done', 'true');
  }

  Future<void> setAccentColor(Color color) async {
    state = state.copyWith(accentColor: color);
    final hex =
        '#${color.toARGB32().toRadixString(16).padLeft(8, '0').substring(2).toUpperCase()}';
    await _persistSetting('ui.active_color', hex);
  }

  Future<void> resetAccentColor() => setAccentColor(kWindChimeSakuraPink);

  Future<void> setAccentFromCover(bool enabled) async {
    if (state.accentFromCover == enabled) return;
    state = state.copyWith(accentFromCover: enabled);
    await _persistSetting('ui.accent_from_cover', enabled ? 'true' : 'false');
  }

  Future<void> setFontDisplayMode(FontDisplayMode mode) async {
    if (state.fontDisplayMode == mode) return;
    state = state.copyWith(fontDisplayMode: mode);
    await _persistSetting('ui.font_display_mode', mode.key);
  }

  Future<void> setProgressDragMode(ProgressDragMode mode) async {
    if (state.progressDragMode == mode) return;
    state = state.copyWith(progressDragMode: mode);
    await _persistSetting('player.progress_drag_mode', mode.key);
  }

  Future<void> setProgressShowAudioInfo(bool enabled) async {
    if (state.progressShowAudioInfo == enabled) return;
    state = state.copyWith(progressShowAudioInfo: enabled);
    await _persistSetting(
      'player.progress_show_audio_info',
      enabled ? 'true' : 'false',
    );
  }

  Future<void> setTapCoverToggleLyrics(bool enabled) async {
    if (state.tapCoverToggleLyrics == enabled) return;
    state = state.copyWith(tapCoverToggleLyrics: enabled);
    await _persistSetting(
      'player.tap_cover_toggle_lyrics',
      enabled ? 'true' : 'false',
    );
  }

  Future<void> setCoverSwipeAction(CoverSwipeAction action) async {
    if (state.coverSwipeAction == action) return;
    state = state.copyWith(coverSwipeAction: action);
    await _persistSetting('player.cover_swipe_action', action.key);
  }

  Future<void> setScanOnLaunch(bool enabled) async {
    if (state.scanOnLaunch == enabled) return;
    state = state.copyWith(scanOnLaunch: enabled);
    await _persistSetting(
      'library.scan_on_launch',
      enabled ? 'true' : 'false',
    );
  }

  void hydrateAudioDspOptions(AudioAdvancedOptionsDto options) {
    state = state.copyWith(audioOptions: options);
  }

  Future<void> setAudioDspOptions(AudioAdvancedOptionsDto options) async {
    state = state.copyWith(audioOptions: options);
    try {
      await rust_set.setAudioDspOptions(options: options);
      final diag = await rust_app.getAudioDiagnostics();
      ref.read(engineBootstrapProvider.notifier).setDiagnostics(diag);
    } catch (_) {
      // Safe fallback in widget tests without live Rust runtime
    }
  }

  void setBlurIntensityPreview(double sigma) {
    state = state.copyWith(blurIntensity: sigma.clamp(0.0, 50.0));
  }

  Future<void> commitBlurIntensity(double sigma) async {
    final clamped = sigma.clamp(0.0, 50.0);
    state = state.copyWith(blurIntensity: clamped);
    await _persistSetting('ui.blur_intensity', clamped.toStringAsFixed(0));
  }

  Future<void> setButtonHighlight(bool enabled) async {
    state = state.copyWith(buttonHighlightEnabled: enabled);
    await _persistSetting('ui.button_highlight', enabled ? 'true' : 'false');
  }

  /// Toggles visibility of a library tab, strictly enforcing >= 1 visible tab (doc/06 B7).
  Future<bool> toggleLibraryTab(LibraryTabId id, bool enabled) async {
    if (!enabled) {
      final enabledCount = state.tabs.where((t) => t.enabled).length;
      if (enabledCount <= 1) {
        return false;
      }
    }
    final next = state.tabs
        .map((t) => t.id == id ? t.copyWith(enabled: enabled) : t)
        .toList(growable: false);
    state = state.copyWith(tabs: next);
    await _persistSetting('ui.library_tabs', _encodeTabsConfig(next));
    return true;
  }

  Future<void> reorderLibraryTabs(int oldIndex, int newIndex) async {
    final next = List<LibraryTabEntry>.of(state.tabs);
    if (oldIndex < 0 || oldIndex >= next.length) return;
    final item = next.removeAt(oldIndex);
    final target = newIndex.clamp(0, next.length);
    next.insert(target, item);
    state = state.copyWith(tabs: List<LibraryTabEntry>.unmodifiable(next));
    await _persistSetting('ui.library_tabs', _encodeTabsConfig(next));
  }

  Future<void> setAudioBackendPreference(AudioBackendPreferenceDto pref) async {
    final normalized =
        (!state.supportsAAudio || pref == AudioBackendPreferenceDto.openSlEs)
        ? AudioBackendPreferenceDto.openSlEs
        : AudioBackendPreferenceDto.aAudio;
    state = state.copyWith(audioBackendPref: normalized);
    try {
      await rust_set.setAudioBackendPreference(backend: normalized);
    } catch (_) {
      // Ignore if engine not booted yet
    }
  }

  Future<void> _persistSetting(String key, String value) async {
    try {
      await rust_set.setSetting(key: key, value: value);
    } catch (_) {
      // Safe fallback in widget tests without live Rust runtime
    }
  }

  Color? _parseHexColor(String raw) {
    final clean = raw.trim().replaceFirst('#', '');
    if (clean.length == 6) {
      final v = int.tryParse('FF$clean', radix: 16);
      return v != null ? Color(v) : null;
    }
    if (clean.length == 8) {
      final v = int.tryParse(clean, radix: 16);
      return v != null ? Color(v) : null;
    }
    return null;
  }

  String _encodeTabsConfig(List<LibraryTabEntry> entries) {
    return entries
        .map((e) => '${e.id.key}:${e.enabled ? 1 : 0}')
        .join(',');
  }

  List<LibraryTabEntry>? _parseTabsConfig(String raw) {
    if (raw.trim().isEmpty) return null;
    final seen = <LibraryTabId>{};
    final result = <LibraryTabEntry>[];
    for (final part in raw.split(',')) {
      final pair = part.split(':');
      final id = LibraryTabId.fromKey(pair[0].trim());
      if (id == null || id == LibraryTabId.externalTracks || !seen.add(id)) {
        continue;
      }
      final en = pair.length < 2 || pair[1].trim() != '0';
      result.add(LibraryTabEntry(id: id, enabled: en));
    }
    for (final fallback in UiPrefsState.defaultTabs) {
      if (seen.add(fallback.id)) {
        result.add(fallback);
      }
    }
    if (result.every((t) => !t.enabled) && result.isNotEmpty) {
      result[0] = result[0].copyWith(enabled: true);
    }
    return List<LibraryTabEntry>.unmodifiable(result);
  }

  AudioBackendPreferenceDto _parseBackendPref(String raw) {
    return switch (raw.trim().toLowerCase()) {
      'opensles' => AudioBackendPreferenceDto.openSlEs,
      _ => AudioBackendPreferenceDto.aAudio,
    };
  }
}

final uiPrefsProvider = NotifierProvider<UiPrefsNotifier, UiPrefsState>(
  UiPrefsNotifier.new,
);

/// Resolved lyrics state for the currently active playback track.
@immutable
class TrackLyricsViewState {
  const TrackLyricsViewState({
    this.trackId,
    this.priority = LyricsSourcePriorityDto.embeddedFirst,
    this.loading = false,
    this.data,
  });

  final int? trackId;
  final LyricsSourcePriorityDto priority;
  final bool loading;
  final TrackLyricsDto? data;

  bool get hasLyrics =>
      data != null &&
      data!.activeSource != LyricsSourceKindDto.none &&
      data!.lines.isNotEmpty;

  TrackLyricsViewState copyWith({
    int? trackId,
    bool clearTrackId = false,
    LyricsSourcePriorityDto? priority,
    bool? loading,
    TrackLyricsDto? data,
    bool clearData = false,
  }) {
    return TrackLyricsViewState(
      trackId: clearTrackId ? null : (trackId ?? this.trackId),
      priority: priority ?? this.priority,
      loading: loading ?? this.loading,
      data: clearData ? null : (data ?? this.data),
    );
  }
}

class TrackLyricsNotifier extends Notifier<TrackLyricsViewState> {
  int _requestSeq = 0;

  @override
  TrackLyricsViewState build() => const TrackLyricsViewState();

  /// Loads embedded/LRC lyrics for [trackId] under [priority], dropping stale out-of-order responses.
  Future<void> loadForTrack(
    int? trackId,
    LyricsSourcePriorityDto priority, {
    bool forceReload = false,
  }) async {
    if (trackId == null) {
      _requestSeq++;
      if (state.trackId != null || state.data != null || state.loading) {
        state = TrackLyricsViewState(priority: priority);
      }
      return;
    }

    if (!forceReload &&
        state.trackId == trackId &&
        state.priority == priority &&
        (state.loading || state.data?.trackId == trackId)) {
      return;
    }

    final seq = ++_requestSeq;
    // Keep previous track's `data` intact for the ~2ms Rust lookup so the Lyrics viewport
    // can snapshot old lines and roll smoothly Old -> New without a blank-frame flash!
    state = state.copyWith(
      trackId: trackId,
      priority: priority,
      loading: true,
    );

    try {
      final resolved = await rust_lib.getTrackLyrics(
        trackId: trackId,
        priority: priority,
      );
      if (seq != _requestSeq) return;
      state = TrackLyricsViewState(
        trackId: trackId,
        priority: priority,
        loading: false,
        data: resolved,
      );
    } catch (_) {
      if (seq != _requestSeq) return;
      state = TrackLyricsViewState(
        trackId: trackId,
        priority: priority,
        loading: false,
        data: null,
      );
    }
  }

  /// Directly injects resolved lyrics state (used by widget tests without live Rust runtime).
  void setResolvedLyrics(
    TrackLyricsDto? data, {
    LyricsSourcePriorityDto? priority,
  }) {
    _requestSeq++;
    state = TrackLyricsViewState(
      trackId: data?.trackId,
      priority: priority ?? state.priority,
      loading: false,
      data: data,
    );
  }
}

final trackLyricsProvider =
    NotifierProvider<TrackLyricsNotifier, TrackLyricsViewState>(
      TrackLyricsNotifier.new,
    );

/// Active hardware audio output route snapshot reported by Android `AudioManager` (D18).
class AudioOutputRouteNotifier extends Notifier<AudioOutputRouteInfo> {
  @override
  AudioOutputRouteInfo build() => AudioOutputRouteInfo.desktopDefault;

  void update(AudioOutputRouteInfo info) {
    state = info;
  }
}

final audioOutputRouteProvider =
    NotifierProvider<AudioOutputRouteNotifier, AudioOutputRouteInfo>(
      AudioOutputRouteNotifier.new,
    );

/// Live Android system / OEM theme font family state dynamically hot-loaded via
/// `FontLoader` so switching system fonts in MIUI/HyperOS/HarmonyOS/ColorOS/OriginOS
/// updates WindChime immediately without restarting the app or interrupting playback.
@immutable
class SystemFontState {
  const SystemFontState({
    this.familyName,
    this.signature = 'default',
    this.generation = 0,
  });

  final String? familyName;
  final String signature;
  final int generation;
}

class SystemFontNotifier extends Notifier<SystemFontState> {
  int _loadEpoch = 0;

  @override
  SystemFontState build() => const SystemFontState();

  Future<void> applyPlatformFont(SystemFontInfo info) async {
    if (info.signature == state.signature) return;

    final epoch = ++_loadEpoch;
    if (!info.isCustomThemeFont || info.paths.isEmpty) {
      state = SystemFontState(
        familyName: null,
        signature: info.signature,
        generation: state.generation + 1,
      );
      return;
    }

    try {
      final loadedBuffers = <ByteData>[];
      for (final path in info.paths) {
        final file = File(path);
        if (!await file.exists()) continue;
        final bytes = await file.readAsBytes();
        if (bytes.length < 16384) continue;
        loadedBuffers.add(ByteData.sublistView(bytes));
      }
      if (epoch != _loadEpoch) return;

      if (loadedBuffers.isEmpty) {
        state = SystemFontState(
          familyName: null,
          signature: info.signature,
          generation: state.generation + 1,
        );
        return;
      }

      final nextGen = state.generation + 1;
      final nextFamily = 'WindChimeSysFont_$nextGen';
      final loader = FontLoader(nextFamily);
      for (final buf in loadedBuffers) {
        loader.addFont(Future<ByteData>.value(buf));
      }
      await loader.load();
      if (epoch != _loadEpoch) return;

      state = SystemFontState(
        familyName: nextFamily,
        signature: info.signature,
        generation: nextGen,
      );
    } catch (_) {
      // Fall back cleanly to platform sans-serif if font file is unreadable or mid-swap
    }
  }
}

final systemFontProvider =
    NotifierProvider<SystemFontNotifier, SystemFontState>(
      SystemFontNotifier.new,
    );

/// Derived O(1) Liquid Glass theme combining persisted UI prefs + active cover luminance
/// (D17 high-contrast WCAG engine + cover auto-accent with default `CD.png` fallback).
final windChimeGlassThemeProvider = Provider<WindChimeGlassTheme>((ref) {
  final themePrefs = ref.watch(
    uiPrefsProvider.select(
      (s) => (
        accentColor: s.accentColor,
        accentFromCover: s.accentFromCover,
        fontDisplayMode: s.fontDisplayMode,
        blurIntensity: s.blurIntensity,
        buttonHighlightEnabled: s.buttonHighlightEnabled,
      ),
    ),
  );
  final autoIsLight = ref.watch(
    playbackProvider.select((s) => s.isLightCover),
  );
  final palette = ref.watch(playbackProvider.select((s) => s.coverPalette));
  final mediumCoverPath = ref.watch(
    playbackProvider.select((s) => s.activeMediumCoverPath),
  );

  final effectiveIsLight = switch (themePrefs.fontDisplayMode) {
    FontDisplayMode.auto => autoIsLight,
    FontDisplayMode.light => false,
    FontDisplayMode.dark => true,
  };
  final isHighContrast =
      themePrefs.fontDisplayMode == FontDisplayMode.auto &&
      (palette?.isHighContrast ?? false);
  final hasCustomCover =
      mediumCoverPath != null && mediumCoverPath.isNotEmpty;
  final effectiveAccent = resolveCoverAutoAccentColor(
    userAccent: themePrefs.accentColor,
    accentFromCover: themePrefs.accentFromCover,
    hasCustomCover: hasCustomCover,
    palette: palette,
    isLightCover: effectiveIsLight,
  );

  return WindChimeGlassTheme.fromState(
    accentColor: effectiveAccent,
    isLightCover: effectiveIsLight,
    isHighContrastCover: isHighContrast,
    blurIntensity: themePrefs.blurIntensity,
    buttonHighlightEnabled: themePrefs.buttonHighlightEnabled,
  );
});

/// Lifecycle controller initializing Rust engine, subscribing to all 7 FRB streams,
/// and bridging discrete playback transitions with Android `WindChimePlaybackService`.
class WindChimeEngineController {
  WindChimeEngineController(this._ref);

  final Ref _ref;
  final List<StreamSubscription<dynamic>> _subs = [];
  bool _started = false;
  double _preDuckVolume = 1.0;

  Future<void> start() async {
    if (_started) return;
    _started = true;

    WindChimePlatformBridge.instance.attach();
    _subs.add(
      WindChimePlatformBridge.instance.mediaCommands.listen(_handleHostCommand),
    );
    _subs.add(
      WindChimePlatformBridge.instance.audioOutputRouteChanges.listen((info) {
        _ref.read(audioOutputRouteProvider.notifier).update(info);
      }),
    );
    _subs.add(
      WindChimePlatformBridge.instance.systemFontChanges.listen((info) {
        unawaited(_ref.read(systemFontProvider.notifier).applyPlatformFont(info));
      }),
    );
    unawaited(
      WindChimePlatformBridge.instance
          .getAudioOutputRouteInfo()
          .then((info) => _ref.read(audioOutputRouteProvider.notifier).update(info))
          .catchError((_) {}),
    );
    final initialFontFuture = WindChimePlatformBridge.instance
        .getSystemFontInfo()
        .then(
          (info) =>
              _ref.read(systemFontProvider.notifier).applyPlatformFont(info),
        )
        .catchError((_) {});

    try {
      final caps = await WindChimePlatformBridge.instance
          .getDeviceCapabilities()
          .timeout(const Duration(seconds: 2));
      _ref.read(uiPrefsProvider.notifier).setDeviceCapabilities(caps);
    } catch (_) {
      // Safe fallback to defaults if host channel times out during cold boot
    }

    try {
      final supportDir = await getApplicationSupportDirectory();
      final dbPath = '${supportDir.path}/windchime.db';
      final coverCacheDir = '${supportDir.path}/covers';

      final report = await rust_app.initEngine(
        dbPath: dbPath,
        coverCacheDir: coverCacheDir,
      );
      final settings = await rust_set.getAllSettings();
      _ref.read(uiPrefsProvider.notifier).hydrateFromSettings(settings);
      try {
        final audioOpts = await rust_set.getAudioDspOptions();
        _ref.read(uiPrefsProvider.notifier).hydrateAudioDspOptions(audioOpts);
      } catch (_) {
        // Ignore if runtime options unavailable
      }
      final visibleTabs = _ref.read(uiPrefsProvider).visibleTabs;
      if (visibleTabs.isNotEmpty) {
        _ref
            .read(shellNavigationProvider.notifier)
            .syncDefaultLibraryTab(visibleTabs.first);
      }

      AudioDiagnosticsDto? diag;
      try {
        diag = await rust_app.getAudioDiagnostics();
      } catch (_) {
        diag = null;
      }

      // Wait briefly (<= 400ms) for initial OEM system font hydration so Frame 1
      // already paints with the user's active system font on cold start too.
      try {
        await initialFontFuture.timeout(const Duration(milliseconds: 400));
      } catch (_) {
        // Continue immediately; font will still hot-apply once I/O completes.
      }

      _subscribeStreams();
      _ref.read(engineBootstrapProvider.notifier).setReady(report, diag);
      if (!_ref.read(uiPrefsProvider).onboardingDone) {
        _ref
            .read(shellNavigationProvider.notifier)
            .openModal(ActiveModalKind.onboarding);
      } else if (!report.wasWarmReattach &&
          _ref.read(uiPrefsProvider).scanOnLaunch &&
          report.rootCount > 0) {
        // Strictly skip launch quick-scan on warm Activity re-attach (e.g. OEM font/theme reload)!
        unawaited(rust_lib.startScan(fullRescan: false));
      }
    } catch (err) {
      _ref.read(engineBootstrapProvider.notifier).setError(err.toString());
    }
  }

  void _subscribeStreams() {
    _subs.add(
      rust_streams.streamPlaybackState().listen((ev) {
        final prev = _ref.read(playbackProvider);
        _ref.read(playbackProvider.notifier).applyPlaybackState(ev);
        final next = _ref.read(playbackProvider);
        if (prev.status != next.status ||
            prev.isFavorite != next.isFavorite ||
            prev.playMode != next.playMode) {
          _syncAndroidNotification(
            reason: next.status == PlaybackStatusDto.stopped
                ? 'stop'
                : (prev.playMode != next.playMode ? 'mode' : 'state'),
          );
        }
      }),
    );

    _subs.add(
      rust_streams.streamNowPlaying().listen((ev) {
        _ref.read(playbackProvider.notifier).applyNowPlaying(ev);
        _ref
            .read(playbackPositionProvider.notifier)
            .applyTrackChanged(
              generationId: ev.generationId,
              durationMs: ev.track?.durationMs.toInt() ?? 0,
              clearTrack: ev.track == null,
              trackId: ev.track?.id,
            );
        _ref
            .read(queueProvider.notifier)
            .syncCurrentIndex(ev.queueIndex, ev.generationId);
        // Centralized global lyrics sync across ALL themes (Fluid / Native / Agile — W48)!
        unawaited(
          _ref.read(trackLyricsProvider.notifier).loadForTrack(
                ev.track?.id,
                _ref.read(uiPrefsProvider).lyricsPriority,
              ),
        );
        _syncAndroidNotification(reason: 'track');
        _refreshDiagnostics();
      }),
    );

    _subs.add(
      rust_streams.streamPosition().listen((ev) {
        // Isolated 5Hz progress stream: NEVER rebuilds root shell/pages and NEVER
        // triggers Android notification rebuilds! (doc/06 P1 & W16 120fps rule)
        _ref.read(playbackPositionProvider.notifier).applyPosition(ev);
      }),
    );

    _subs.add(
      rust_streams.streamQueue().listen((ev) {
        _ref.read(queueProvider.notifier).applyQueueEvent(ev);
      }),
    );

    _subs.add(
      rust_streams.streamSleepTimer().listen((ev) {
        _ref.read(sleepTimerProvider.notifier).applyEvent(ev);
      }),
    );

    _subs.add(
      rust_streams.streamLibraryEvents().listen((ev) {
        _ref.read(librarySyncProvider.notifier).applyEvent(ev);
      }),
    );

    _subs.add(
      rust_streams.streamToast().listen((ev) {
        final l10n = WindChimeL10n(_ref.read(uiPrefsProvider).language);
        _ref.read(toastProvider.notifier).show(l10n.messageForToast(ev));
      }),
    );
  }

  /// Reloads UI settings, DSP options, and diagnostics immediately after `.nwce` restore.
  Future<void> reloadAfterBackupImport() async {
    final settings = await rust_set.getAllSettings();
    _ref.read(uiPrefsProvider.notifier).hydrateFromSettings(settings);
    try {
      final audioOpts = await rust_set.getAudioDspOptions();
      _ref.read(uiPrefsProvider.notifier).hydrateAudioDspOptions(audioOpts);
    } catch (_) {
      // Safe fallback
    }
    final visibleTabs = _ref.read(uiPrefsProvider).visibleTabs;
    if (visibleTabs.isNotEmpty) {
      _ref
          .read(shellNavigationProvider.notifier)
          .syncDefaultLibraryTab(visibleTabs.first);
    }
    await _refreshDiagnostics();
  }

  Future<void> _refreshDiagnostics() async {
    try {
      final diag = await rust_app.getAudioDiagnostics();
      _ref.read(engineBootstrapProvider.notifier).setDiagnostics(diag);
    } catch (_) {
      // Ignore transient query errors
    }
  }

  Future<void> seekAndSync(int positionMs) async {
    final clamped = positionMs < 0 ? 0 : positionMs;
    // Lock incoming 5Hz ticks to the optimistic target while Rust advances its seek generation,
    // preventing stale pre-seek ticks from snapping lyrics/progress back and forth!
    _ref
        .read(playbackPositionProvider.notifier)
        .setScrubbing(true, previewPositionMs: clamped);
    try {
      final nextGen = await rust_pb.seekTo(positionMs: BigInt.from(clamped));
      _ref
          .read(playbackPositionProvider.notifier)
          .commitSeek(positionMs: clamped, generationId: nextGen);
      await _syncAndroidNotification(reason: 'seek');
    } catch (_) {
      _ref
          .read(playbackPositionProvider.notifier)
          .setScrubbing(false, previewPositionMs: clamped);
    }
  }

  Future<void> toggleCurrentFavorite() async {
    final track = _ref.read(playbackProvider).track;
    if (track == null) return;
    final nextFav = await rust_lib.toggleFavorite(trackId: track.id);
    _ref.read(playbackProvider.notifier).setFavoriteOptimistic(nextFav);
    if (nextFav) {
      _ref.read(toastProvider.notifier).show(WindChimeCopy.toastLikeAdded);
    }
    await _syncAndroidNotification(reason: 'favorite');
  }

  /// Wipes all cached files, SQLite tables, playback state, and UI prefs to fresh-install defaults,
  /// then exits cleanly so the next launch enters the fresh-install Welcome flow.
  Future<void> resetAppData() async {
    await rust_app.resetAppData();
    await WindChimePlatformBridge.instance.clearAvatarImage();
    PaintingBinding.instance.imageCache.clear();
    PaintingBinding.instance.imageCache.clearLiveImages();
    _ref.read(uiPrefsProvider.notifier).resetToDefaults(showOnboarding: true);
    _ref.read(shellNavigationProvider.notifier).resetToInitial();
    await _syncAndroidNotification(reason: 'stop');
    await WindChimePlatformBridge.instance.exitApp();
  }

  Future<void> _syncAndroidNotification({required String reason}) async {
    final pb = _ref.read(playbackProvider);
    final pos = _ref.read(playbackPositionProvider);
    final track = pb.track;
    if (track == null && reason != 'stop') return;
    final l10n = WindChimeL10n(_ref.read(uiPrefsProvider).language);
    await WindChimePlatformBridge.instance.syncMediaState(
      trackId: track?.id.toInt() ?? -1,
      title: track?.title ?? l10n.appName,
      artist: track?.artistDisplay ?? '',
      album: track?.albumName ?? '',
      coverPath: pb.activeMediumCoverPath ?? '',
      durationMs: pos.durationMs > 0 ? pos.durationMs : pb.durationMs,
      positionMs: pos.positionMs,
      isPlaying: pb.isPlaying,
      isFavorite: pb.isFavorite,
      playMode: pb.playMode.name,
      reason: reason,
    );
  }

  Future<void> _handleHostCommand(MediaHostCommand cmd) async {
    try {
      switch (cmd.command) {
        case 'play':
          await rust_pb.play();
          break;
        case 'pause':
          await rust_pb.pause();
          break;
        case 'toggle_play_pause':
          if (_ref.read(playbackProvider).isPlaying) {
            await rust_pb.pause();
          } else {
            await rust_pb.play();
          }
          break;
        case 'next':
          _ref.read(playbackProvider.notifier).hintTrackSwitchDirection(1);
          await rust_pb.nextTrack();
          break;
        case 'prev':
          _ref.read(playbackProvider.notifier).hintTrackSwitchDirection(-1);
          await rust_pb.prevTrack();
          break;
        case 'stop':
          await rust_pb.stop();
          break;
        case 'seek':
          if (cmd.positionMs != null) {
            await seekAndSync(cmd.positionMs!);
          }
          break;
        case 'fast_forward':
          final ffPos = _ref.read(playbackPositionProvider);
          final ffDur = ffPos.durationMs > 0
              ? ffPos.durationMs
              : _ref.read(playbackProvider).durationMs;
          final ffTarget = ffDur > 0
              ? (ffPos.positionMs + 10000).clamp(0, ffDur)
              : ffPos.positionMs + 10000;
          await seekAndSync(ffTarget);
          break;
        case 'rewind':
          final rwPos = _ref.read(playbackPositionProvider).positionMs;
          await seekAndSync((rwPos - 10000).clamp(0, 1 << 30));
          break;
        case 'toggle_favorite':
          await toggleCurrentFavorite();
          break;
        case 'cycle_play_mode':
          final current = _ref.read(playbackProvider).playMode;
          final next = switch (current) {
            PlayModeDto.listLoop => PlayModeDto.singleLoop,
            PlayModeDto.singleLoop => PlayModeDto.shuffle,
            PlayModeDto.shuffle => PlayModeDto.sequential,
            PlayModeDto.sequential => PlayModeDto.listLoop,
          };
          final l10n = WindChimeL10n(_ref.read(uiPrefsProvider).language);
          _ref.read(toastProvider.notifier).show(l10n.playModeLabel(next));
          await rust_pb.setPlayMode(mode: next);
          break;
        case 'duck':
          _preDuckVolume = _ref.read(playbackProvider).volume;
          final duckVol = (cmd.volume ?? 0.3).clamp(0.0, 1.0);
          await rust_pb.setVolume(
            volume: (_preDuckVolume * duckVol).clamp(0.0, 1.0),
          );
          break;
        case 'unduck':
          await rust_pb.setVolume(volume: _preDuckVolume.clamp(0.0, 1.0));
          break;
      }
    } catch (e) {
      debugPrint('WindChime host command ${cmd.command} failed: $e');
    }
  }

  void dispose() {
    for (final sub in _subs) {
      sub.cancel();
    }
    _subs.clear();
  }
}

final engineControllerProvider = Provider<WindChimeEngineController>((ref) {
  final controller = WindChimeEngineController(ref);
  ref.onDispose(controller.dispose);
  return controller;
});
