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
import 'package:windchime/core/l10n/windchime_l10n.dart';
import 'package:windchime/core/theme/windchime_brand_colors.dart';
import 'package:windchime/core/ui_host/windchime_ui_mode.dart';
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

/// Per-theme isolated UI appearance & interaction preferences (D20).
///
/// Every WindChime theme (`fluid`, `native`, `agile`, `web`, and any future theme)
/// owns an independent [ThemeUiPrefs] slice persisted under `ui.theme.<id>.*`
/// in SQLite `app_kv`. Modifying accent color, blur, typography, lyrics layout,
/// progress/cover gestures, or library tabs in one theme NEVER mutates another.
@immutable
class ThemeUiPrefs {
  const ThemeUiPrefs({
    this.accentColor = kWindChimeSakuraPink,
    this.accentFromCover = false,
    this.hapticEnabled = true,
    this.fontDisplayMode = FontDisplayMode.auto,
    this.progressDragMode = ProgressDragMode.hybrid,
    this.progressShowAudioInfo = true,
    this.tapCoverToggleLyrics = false,
    this.coverSwipeAction = CoverSwipeAction.lyrics,
    this.blurIntensity = 50.0,
    this.buttonHighlightEnabled = true,
    this.lyricsFontSize = UiPrefsState.defaultLyricsFontSize,
    this.lyricsAnimSpeed = UiPrefsState.defaultLyricsAnimSpeed,
    this.lyricsLineStaggerMs = UiPrefsState.defaultLyricsLineStaggerMs,
    this.tabs = UiPrefsState.defaultTabs,
    this.settingsAvatarPath,
    this.pauseAmbientOnStop = true,
    this.autoOpenPlayerOnTap = true,
  });

  final Color accentColor;
  final bool accentFromCover;
  final bool hapticEnabled;
  final FontDisplayMode fontDisplayMode;
  final ProgressDragMode progressDragMode;
  final bool progressShowAudioInfo;
  final bool tapCoverToggleLyrics;
  final CoverSwipeAction coverSwipeAction;
  final double blurIntensity;
  final bool buttonHighlightEnabled;
  final double lyricsFontSize;
  final double lyricsAnimSpeed;
  final int lyricsLineStaggerMs;
  final List<LibraryTabEntry> tabs;

  /// Exclusive to `fluid_ui` (`ui.theme.fluid.settings_avatar_path`, D20).
  final String? settingsAvatarPath;

  /// Exclusive to `agile_ui` (`ui.theme.agile.pause_ambient_on_stop`, D20).
  final bool pauseAmbientOnStop;

  /// Exclusive to `agile_ui` (`ui.theme.agile.auto_open_player_on_tap`, D20):
  /// whether tapping a song in File Manager automatically expands the Music Circle.
  final bool autoOpenPlayerOnTap;

  List<LibraryTabId> get visibleTabs =>
      tabs.where((t) => t.enabled).map((t) => t.id).toList(growable: false);

  ThemeUiPrefs copyWith({
    Color? accentColor,
    bool? accentFromCover,
    bool? hapticEnabled,
    FontDisplayMode? fontDisplayMode,
    ProgressDragMode? progressDragMode,
    bool? progressShowAudioInfo,
    bool? tapCoverToggleLyrics,
    CoverSwipeAction? coverSwipeAction,
    double? blurIntensity,
    bool? buttonHighlightEnabled,
    double? lyricsFontSize,
    double? lyricsAnimSpeed,
    int? lyricsLineStaggerMs,
    List<LibraryTabEntry>? tabs,
    String? settingsAvatarPath,
    bool clearSettingsAvatarPath = false,
    bool? pauseAmbientOnStop,
    bool? autoOpenPlayerOnTap,
  }) {
    return ThemeUiPrefs(
      accentColor: accentColor ?? this.accentColor,
      accentFromCover: accentFromCover ?? this.accentFromCover,
      hapticEnabled: hapticEnabled ?? this.hapticEnabled,
      fontDisplayMode: fontDisplayMode ?? this.fontDisplayMode,
      progressDragMode: progressDragMode ?? this.progressDragMode,
      progressShowAudioInfo:
          progressShowAudioInfo ?? this.progressShowAudioInfo,
      tapCoverToggleLyrics: tapCoverToggleLyrics ?? this.tapCoverToggleLyrics,
      coverSwipeAction: coverSwipeAction ?? this.coverSwipeAction,
      blurIntensity: blurIntensity ?? this.blurIntensity,
      buttonHighlightEnabled:
          buttonHighlightEnabled ?? this.buttonHighlightEnabled,
      lyricsFontSize: lyricsFontSize ?? this.lyricsFontSize,
      lyricsAnimSpeed: lyricsAnimSpeed ?? this.lyricsAnimSpeed,
      lyricsLineStaggerMs: lyricsLineStaggerMs ?? this.lyricsLineStaggerMs,
      tabs: tabs ?? this.tabs,
      settingsAvatarPath: clearSettingsAvatarPath
          ? null
          : (settingsAvatarPath ?? this.settingsAvatarPath),
      pauseAmbientOnStop: pauseAmbientOnStop ?? this.pauseAmbientOnStop,
      autoOpenPlayerOnTap: autoOpenPlayerOnTap ?? this.autoOpenPlayerOnTap,
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    if (other is! ThemeUiPrefs) return false;
    if (other.accentColor != accentColor ||
        other.accentFromCover != accentFromCover ||
        other.hapticEnabled != hapticEnabled ||
        other.fontDisplayMode != fontDisplayMode ||
        other.progressDragMode != progressDragMode ||
        other.progressShowAudioInfo != progressShowAudioInfo ||
        other.tapCoverToggleLyrics != tapCoverToggleLyrics ||
        other.coverSwipeAction != coverSwipeAction ||
        other.blurIntensity != blurIntensity ||
        other.buttonHighlightEnabled != buttonHighlightEnabled ||
        other.lyricsFontSize != lyricsFontSize ||
        other.lyricsAnimSpeed != lyricsAnimSpeed ||
        other.lyricsLineStaggerMs != lyricsLineStaggerMs ||
        other.settingsAvatarPath != settingsAvatarPath ||
        other.pauseAmbientOnStop != pauseAmbientOnStop ||
        other.autoOpenPlayerOnTap != autoOpenPlayerOnTap ||
        other.tabs.length != tabs.length) {
      return false;
    }
    for (int i = 0; i < tabs.length; i++) {
      if (other.tabs[i].id != tabs[i].id ||
          other.tabs[i].enabled != tabs[i].enabled) {
        return false;
      }
    }
    return true;
  }

  @override
  int get hashCode => Object.hash(
    accentColor,
    accentFromCover,
    hapticEnabled,
    fontDisplayMode,
    progressDragMode,
    progressShowAudioInfo,
    tapCoverToggleLyrics,
    coverSwipeAction,
    blurIntensity,
    buttonHighlightEnabled,
    lyricsFontSize,
    lyricsAnimSpeed,
    lyricsLineStaggerMs,
    settingsAvatarPath,
    pauseAmbientOnStop,
    autoOpenPlayerOnTap,
    tabs.length,
  );
}

/// Persisted application & per-theme UI preferences backed by SQLite `app_kv` (D20).
///
/// Global engine/hardware/data settings (`uiMode`, `language`, `audioOptions`,
/// `audioBackendPref`, `scanOnLaunch`, `lyricsPriority`, `sleepStopAfterCurrent`,
/// `queueShuffleLocked`) live at top level, while ALL theme-specific UI settings
/// (including per-theme `hapticEnabled`, accent color, gestures, blur, lyrics,
/// and tabs) live physically isolated inside [themePrefs].
@immutable
class UiPrefsState {
  const UiPrefsState({
    this.uiMode = WindChimeUiMode.fluid,
    this.themePrefs = const <WindChimeUiMode, ThemeUiPrefs>{},
    this.scanOnLaunch = false,
    this.audioOptions = kDefaultAudioAdvancedOptions,
    this.lyricsPriority = LyricsSourcePriorityDto.embeddedFirst,
    this.audioBackendPref = AudioBackendPreferenceDto.aAudio,
    this.onboardingDone = true,
    this.language = WindChimeLanguage.zh,
    this.sleepStopAfterCurrent = false,
    this.queueShuffleLocked = false,
    this.supportsAAudio = true,
    this.androidSdkInt = 34,
    this.hasAmplitudeControl = false,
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

  /// Canonical per-theme `app_kv` key builder: `ui.theme.<theme_id>.<field>`.
  static String themeKey(WindChimeUiMode mode, String field) =>
      'ui.theme.${mode.name}.$field';

  final WindChimeUiMode uiMode;
  final Map<WindChimeUiMode, ThemeUiPrefs> themePrefs;
  final bool scanOnLaunch;
  final AudioAdvancedOptionsDto audioOptions;
  final LyricsSourcePriorityDto lyricsPriority;
  final AudioBackendPreferenceDto audioBackendPref;
  final bool onboardingDone;
  final WindChimeLanguage language;
  final bool sleepStopAfterCurrent;
  final bool queueShuffleLocked;
  final bool supportsAAudio;
  final int androidSdkInt;
  final bool hasAmplitudeControl;

  /// Returns the physically isolated [ThemeUiPrefs] slice for [mode].
  ThemeUiPrefs prefsFor(WindChimeUiMode mode) =>
      themePrefs[mode] ?? const ThemeUiPrefs();

  /// Returns the [ThemeUiPrefs] slice for the currently active [uiMode].
  ThemeUiPrefs get activeThemePrefs => prefsFor(uiMode);

  // Active-theme convenience getters (every UI reads ONLY its own isolated slice!)
  Color get accentColor => activeThemePrefs.accentColor;
  bool get accentFromCover => activeThemePrefs.accentFromCover;
  bool get hapticEnabled => activeThemePrefs.hapticEnabled;
  FontDisplayMode get fontDisplayMode => activeThemePrefs.fontDisplayMode;
  ProgressDragMode get progressDragMode => activeThemePrefs.progressDragMode;
  bool get progressShowAudioInfo => activeThemePrefs.progressShowAudioInfo;
  bool get tapCoverToggleLyrics => activeThemePrefs.tapCoverToggleLyrics;
  CoverSwipeAction get coverSwipeAction => activeThemePrefs.coverSwipeAction;
  double get blurIntensity => activeThemePrefs.blurIntensity;
  bool get buttonHighlightEnabled => activeThemePrefs.buttonHighlightEnabled;
  double get lyricsFontSize => activeThemePrefs.lyricsFontSize;
  double get lyricsAnimSpeed => activeThemePrefs.lyricsAnimSpeed;
  int get lyricsLineStaggerMs => activeThemePrefs.lyricsLineStaggerMs;
  List<LibraryTabEntry> get tabs => activeThemePrefs.tabs;
  List<LibraryTabId> get visibleTabs => activeThemePrefs.visibleTabs;

  /// Agile-exclusive preference (`ui.theme.agile.pause_ambient_on_stop`).
  bool get agilePauseAmbientOnStop =>
      prefsFor(WindChimeUiMode.agile).pauseAmbientOnStop;

  /// Agile-exclusive preference (`ui.theme.agile.auto_open_player_on_tap`).
  bool get agileAutoOpenPlayerOnTap =>
      prefsFor(WindChimeUiMode.agile).autoOpenPlayerOnTap;

  /// Fluid-exclusive Settings avatar path (`ui.theme.fluid.settings_avatar_path`).
  String? get fluidSettingsAvatarPath =>
      prefsFor(WindChimeUiMode.fluid).settingsAvatarPath;

  /// Alias reading the Fluid-exclusive Settings avatar (kept for `.nwce` backup parity).
  String? get settingsAvatarPath => fluidSettingsAvatarPath;

  UiPrefsState copyWithThemePrefs(
    WindChimeUiMode mode,
    ThemeUiPrefs Function(ThemeUiPrefs current) update,
  ) {
    final current = prefsFor(mode);
    final updated = update(current);
    if (updated == current && themePrefs.containsKey(mode)) {
      return this;
    }
    final nextMap = Map<WindChimeUiMode, ThemeUiPrefs>.of(themePrefs);
    nextMap[mode] = updated;
    return copyWith(
      themePrefs: Map<WindChimeUiMode, ThemeUiPrefs>.unmodifiable(nextMap),
    );
  }

  UiPrefsState copyWith({
    WindChimeUiMode? uiMode,
    Map<WindChimeUiMode, ThemeUiPrefs>? themePrefs,
    bool? scanOnLaunch,
    AudioAdvancedOptionsDto? audioOptions,
    LyricsSourcePriorityDto? lyricsPriority,
    AudioBackendPreferenceDto? audioBackendPref,
    bool? onboardingDone,
    WindChimeLanguage? language,
    bool? sleepStopAfterCurrent,
    bool? queueShuffleLocked,
    bool? supportsAAudio,
    int? androidSdkInt,
    bool? hasAmplitudeControl,
  }) {
    return UiPrefsState(
      uiMode: uiMode ?? this.uiMode,
      themePrefs: themePrefs ?? this.themePrefs,
      scanOnLaunch: scanOnLaunch ?? this.scanOnLaunch,
      audioOptions: audioOptions ?? this.audioOptions,
      lyricsPriority: lyricsPriority ?? this.lyricsPriority,
      audioBackendPref: audioBackendPref ?? this.audioBackendPref,
      onboardingDone: onboardingDone ?? this.onboardingDone,
      language: language ?? this.language,
      sleepStopAfterCurrent:
          sleepStopAfterCurrent ?? this.sleepStopAfterCurrent,
      queueShuffleLocked: queueShuffleLocked ?? this.queueShuffleLocked,
      supportsAAudio: supportsAAudio ?? this.supportsAAudio,
      androidSdkInt: androidSdkInt ?? this.androidSdkInt,
      hasAmplitudeControl: hasAmplitudeControl ?? this.hasAmplitudeControl,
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
    WindChimeHaptics.setEnabled(initial.hapticEnabled);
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
    bool scanOnLaunch = state.scanOnLaunch;
    String? legacyHapticEnabledRaw;
    LyricsSourcePriorityDto lyricsPriority = state.lyricsPriority;
    AudioBackendPreferenceDto backend = state.audioBackendPref;
    bool onboardingDone = false;
    WindChimeLanguage language = state.language;
    bool sleepStopAfterCurrent = state.sleepStopAfterCurrent;
    bool queueShuffleLocked = state.queueShuffleLocked;
    bool legacyScopedMigrated = false;
    bool legacyHapticMigrated = false;
    bool hasLegacyFlatUiKeys = false;

    final nextThemePrefs = Map<WindChimeUiMode, ThemeUiPrefs>.of(
      state.themePrefs,
    );
    final explicitScopedFields = <String>{};

    // Pass 1: Hydrate global engine/app settings & active theme mode.
    for (final entry in entries) {
      switch (entry.key) {
        case 'ui.theme_scoped_v1_migrated':
          legacyScopedMigrated = entry.value == 'true' || entry.value == '1';
          break;
        case 'ui.theme_haptic_v2_migrated':
          legacyHapticMigrated = entry.value == 'true' || entry.value == '1';
          break;
        case 'ui.theme_mode':
          uiMode = WindChimeUiMode.fromKey(entry.value);
          break;
        case 'library.scan_on_launch':
          scanOnLaunch = entry.value == 'true' || entry.value == '1';
          break;
        case 'ui.haptic_enabled':
          legacyHapticEnabledRaw = entry.value;
          break;
        case 'ui.lyrics_priority':
          lyricsPriority = entry.value.trim().toLowerCase() == 'lrc'
              ? LyricsSourcePriorityDto.lrcFirst
              : LyricsSourcePriorityDto.embeddedFirst;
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
      }
    }

    // Pass 2: Hydrate theme-scoped settings (`ui.theme.<theme_id>.<field>`, D20).
    for (final entry in entries) {
      const prefix = 'ui.theme.';
      if (!entry.key.startsWith(prefix)) continue;
      final rest = entry.key.substring(prefix.length);
      final dot = rest.indexOf('.');
      if (dot <= 0 || dot >= rest.length - 1) continue;
      final modeToken = rest.substring(0, dot);
      final field = rest.substring(dot + 1);
      final mode = _tryParseScopedThemeMode(modeToken);
      if (mode == null) continue;
      final current = nextThemePrefs[mode] ?? const ThemeUiPrefs();
      final updated = _applyThemeField(current, field, entry.value);
      if (updated != null) {
        nextThemePrefs[mode] = updated;
        explicitScopedFields.add('${mode.name}.$field');
      }
    }

    // Pass 3: Smooth ONE-TIME migration from legacy flat `ui.*` / `player.*` keys
    // ONLY when `ui.theme_scoped_v1_migrated` has not yet been stamped (D20).
    final migratedKeysToPersist = <String, String>{};
    if (!legacyScopedMigrated) {
      for (final entry in entries) {
        final (WindChimeUiMode? targetMode, String? field) = switch (entry.key) {
          'ui.settings_avatar_path' => (
            WindChimeUiMode.fluid,
            'settings_avatar_path',
          ),
          'ui.agile_pause_ambient_on_stop' => (
            WindChimeUiMode.agile,
            'pause_ambient_on_stop',
          ),
          'ui.active_color' || 'active_color' => (uiMode, 'active_color'),
          'ui.accent_from_cover' => (uiMode, 'accent_from_cover'),
          'ui.font_display_mode' => (uiMode, 'font_display_mode'),
          'player.progress_drag_mode' => (uiMode, 'progress_drag_mode'),
          'player.progress_show_audio_info' => (
            uiMode,
            'progress_show_audio_info',
          ),
          'player.tap_cover_toggle_lyrics' => (
            uiMode,
            'tap_cover_toggle_lyrics',
          ),
          'player.cover_swipe_action' => (uiMode, 'cover_swipe_action'),
          'ui.blur_intensity' || 'blur' => (uiMode, 'blur_intensity'),
          'ui.button_highlight' || 'highlight' => (uiMode, 'button_highlight'),
          'ui.lyrics_font_size' => (uiMode, 'lyrics_font_size'),
          'ui.lyrics_anim_speed' => (uiMode, 'lyrics_anim_speed'),
          'ui.lyrics_line_stagger_ms' => (uiMode, 'lyrics_line_stagger_ms'),
          'ui.library_tabs' => (uiMode, 'library_tabs'),
          _ => (null, null),
        };
        if (targetMode == null || field == null) continue;
        hasLegacyFlatUiKeys = true;
        if (explicitScopedFields.contains('${targetMode.name}.$field')) {
          continue;
        }
        final current = nextThemePrefs[targetMode] ?? const ThemeUiPrefs();
        final updated = _applyThemeField(current, field, entry.value);
        if (updated != null) {
          nextThemePrefs[targetMode] = updated;
          migratedKeysToPersist[UiPrefsState.themeKey(targetMode, field)] =
              entry.value;
        }
      }
    }

    // One-time migration of legacy global `ui.haptic_enabled` into active theme slice
    bool shouldStampHapticMigration = false;
    if (!legacyHapticMigrated && legacyHapticEnabledRaw != null) {
      shouldStampHapticMigration = true;
      if (!explicitScopedFields.contains('${uiMode.name}.haptic_enabled')) {
        final current = nextThemePrefs[uiMode] ?? const ThemeUiPrefs();
        final updated = _applyThemeField(
          current,
          'haptic_enabled',
          legacyHapticEnabledRaw,
        );
        if (updated != null) {
          nextThemePrefs[uiMode] = updated;
          migratedKeysToPersist[UiPrefsState.themeKey(
            uiMode,
            'haptic_enabled',
          )] = legacyHapticEnabledRaw;
        }
      }
    }

    if (!state.supportsAAudio) {
      backend = AudioBackendPreferenceDto.openSlEs;
    }

    final nextState = state.copyWith(
      uiMode: uiMode,
      themePrefs: Map<WindChimeUiMode, ThemeUiPrefs>.unmodifiable(
        nextThemePrefs,
      ),
      scanOnLaunch: scanOnLaunch,
      lyricsPriority: lyricsPriority,
      audioBackendPref: backend,
      onboardingDone: onboardingDone,
      language: language,
      sleepStopAfterCurrent: sleepStopAfterCurrent,
      queueShuffleLocked: queueShuffleLocked,
    );
    WindChimeHaptics.setEnabled(nextState.hapticEnabled);
    state = nextState;

    final bool stampV1 =
        !legacyScopedMigrated &&
        (hasLegacyFlatUiKeys || explicitScopedFields.isNotEmpty);
    if (stampV1 || shouldStampHapticMigration) {
      unawaited(
        _commitLegacyScopedMigration(
          migratedKeysToPersist,
          stampV1: stampV1,
          stampHapticV2: shouldStampHapticMigration,
        ),
      );
    }
  }

  Future<void> _commitLegacyScopedMigration(
    Map<String, String> migrated, {
    required bool stampV1,
    required bool stampHapticV2,
  }) async {
    for (final kv in migrated.entries) {
      await _persistSetting(kv.key, kv.value);
    }
    if (stampV1) {
      await _persistSetting('ui.theme_scoped_v1_migrated', 'true');
    }
    if (stampHapticV2) {
      await _persistSetting('ui.theme_haptic_v2_migrated', 'true');
    }
  }

  WindChimeUiMode? _tryParseScopedThemeMode(String raw) {
    final normalized = raw.trim().toLowerCase();
    if (normalized == 'simple' || normalized == 'simple_ui') {
      return WindChimeUiMode.native;
    }
    for (final mode in WindChimeUiMode.values) {
      if (mode.name == normalized || mode.key == normalized) {
        return mode;
      }
    }
    return null;
  }

  ThemeUiPrefs? _applyThemeField(
    ThemeUiPrefs current,
    String field,
    String rawValue,
  ) {
    switch (field) {
      case 'active_color':
        final parsed = _parseHexColor(rawValue);
        return parsed != null ? current.copyWith(accentColor: parsed) : null;
      case 'accent_from_cover':
        return current.copyWith(
          accentFromCover: rawValue == 'true' || rawValue == '1',
        );
      case 'haptic_enabled':
        return current.copyWith(
          hapticEnabled: rawValue == 'true' || rawValue == '1',
        );
      case 'font_display_mode':
        return current.copyWith(
          fontDisplayMode: FontDisplayMode.fromKey(rawValue),
        );
      case 'progress_drag_mode':
        return current.copyWith(
          progressDragMode: ProgressDragMode.fromKey(rawValue),
        );
      case 'progress_show_audio_info':
        return current.copyWith(
          progressShowAudioInfo: rawValue == 'true' || rawValue == '1',
        );
      case 'tap_cover_toggle_lyrics':
        return current.copyWith(
          tapCoverToggleLyrics: rawValue == 'true' || rawValue == '1',
        );
      case 'cover_swipe_action':
        return current.copyWith(
          coverSwipeAction: CoverSwipeAction.fromKey(rawValue),
        );
      case 'blur_intensity':
        final parsed = double.tryParse(rawValue);
        return parsed != null
            ? current.copyWith(blurIntensity: parsed.clamp(0.0, 50.0))
            : null;
      case 'button_highlight':
        return current.copyWith(
          buttonHighlightEnabled: rawValue == 'true' || rawValue == '1',
        );
      case 'lyrics_font_size':
        final parsed = double.tryParse(rawValue);
        return parsed != null
            ? current.copyWith(
                lyricsFontSize: parsed.clamp(
                  UiPrefsState.minLyricsFontSize,
                  UiPrefsState.maxLyricsFontSize,
                ),
              )
            : null;
      case 'lyrics_anim_speed':
        final parsed = double.tryParse(rawValue);
        return parsed != null
            ? current.copyWith(
                lyricsAnimSpeed: parsed.clamp(
                  UiPrefsState.minLyricsAnimSpeed,
                  UiPrefsState.maxLyricsAnimSpeed,
                ),
              )
            : null;
      case 'lyrics_line_stagger_ms':
        final parsed = int.tryParse(rawValue);
        return parsed != null
            ? current.copyWith(
                lyricsLineStaggerMs: parsed.clamp(
                  UiPrefsState.minLyricsLineStaggerMs,
                  UiPrefsState.maxLyricsLineStaggerMs,
                ),
              )
            : null;
      case 'library_tabs':
        final parsed = _parseTabsConfig(rawValue);
        return parsed != null ? current.copyWith(tabs: parsed) : null;
      case 'settings_avatar_path':
        final trimmed = rawValue.trim();
        return current.copyWith(
          settingsAvatarPath: trimmed.isEmpty ? null : trimmed,
          clearSettingsAvatarPath: trimmed.isEmpty,
        );
      case 'pause_ambient_on_stop':
        return current.copyWith(
          pauseAmbientOnStop: rawValue != 'false' && rawValue != '0',
        );
      case 'auto_open_player_on_tap':
        return current.copyWith(
          autoOpenPlayerOnTap: rawValue != 'false' && rawValue != '0',
        );
      default:
        return null;
    }
  }

  Future<void> setUiMode(WindChimeUiMode mode) async {
    if (state.uiMode == mode) return;
    final nextState = state.copyWith(uiMode: mode);
    WindChimeHaptics.setEnabled(nextState.hapticEnabled);
    state = nextState;
    await _persistSetting('ui.theme_mode', mode.key);
  }

  Future<void> setAgilePauseAmbientOnStop(bool enabled) async {
    const target = WindChimeUiMode.agile;
    if (state.prefsFor(target).pauseAmbientOnStop == enabled) return;
    state = state.copyWithThemePrefs(
      target,
      (t) => t.copyWith(pauseAmbientOnStop: enabled),
    );
    await _persistSetting(
      UiPrefsState.themeKey(target, 'pause_ambient_on_stop'),
      enabled ? 'true' : 'false',
    );
  }

  Future<void> setAgileAutoOpenPlayerOnTap(bool enabled) async {
    const target = WindChimeUiMode.agile;
    if (state.prefsFor(target).autoOpenPlayerOnTap == enabled) return;
    state = state.copyWithThemePrefs(
      target,
      (t) => t.copyWith(autoOpenPlayerOnTap: enabled),
    );
    await _persistSetting(
      UiPrefsState.themeKey(target, 'auto_open_player_on_tap'),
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

  /// Persists the Settings avatar exclusively for `fluid_ui` (D20).
  Future<void> setSettingsAvatarPath(String? path) async {
    const target = WindChimeUiMode.fluid;
    final trimmed = path?.trim();
    final effective = (trimmed == null || trimmed.isEmpty) ? null : trimmed;
    state = state.copyWithThemePrefs(
      target,
      (t) => t.copyWith(
        settingsAvatarPath: effective,
        clearSettingsAvatarPath: effective == null,
      ),
    );
    await _persistSetting(
      UiPrefsState.themeKey(target, 'settings_avatar_path'),
      effective ?? '',
    );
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
    WindChimeHaptics.setEnabled(next.hapticEnabled);
    state = next;
  }

  Future<void> setHapticEnabled(
    bool enabled, {
    WindChimeUiMode? targetMode,
  }) async {
    final target = targetMode ?? state.uiMode;
    state = state.copyWithThemePrefs(
      target,
      (t) => t.copyWith(hapticEnabled: enabled),
    );
    if (target == state.uiMode) {
      WindChimeHaptics.setEnabled(enabled);
      if (enabled) {
        WindChimeHaptics.tap();
      }
    }
    await _persistSetting(
      UiPrefsState.themeKey(target, 'haptic_enabled'),
      enabled ? 'true' : 'false',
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

  Future<void> setLyricsFontSize(
    double size, {
    WindChimeUiMode? targetMode,
  }) async {
    final target = targetMode ?? state.uiMode;
    final clamped = size.clamp(
      UiPrefsState.minLyricsFontSize,
      UiPrefsState.maxLyricsFontSize,
    );
    if ((state.prefsFor(target).lyricsFontSize - clamped).abs() < 0.01) return;
    state = state.copyWithThemePrefs(
      target,
      (t) => t.copyWith(lyricsFontSize: clamped),
    );
    await _persistSetting(
      UiPrefsState.themeKey(target, 'lyrics_font_size'),
      clamped.toStringAsFixed(0),
    );
  }

  Future<void> setLyricsAnimSpeed(
    double speed, {
    WindChimeUiMode? targetMode,
  }) async {
    final target = targetMode ?? state.uiMode;
    final clamped = (speed.clamp(
      UiPrefsState.minLyricsAnimSpeed,
      UiPrefsState.maxLyricsAnimSpeed,
    ) * 10.0).round() / 10.0;
    if ((state.prefsFor(target).lyricsAnimSpeed - clamped).abs() < 0.01) return;
    state = state.copyWithThemePrefs(
      target,
      (t) => t.copyWith(lyricsAnimSpeed: clamped),
    );
    await _persistSetting(
      UiPrefsState.themeKey(target, 'lyrics_anim_speed'),
      clamped.toStringAsFixed(1),
    );
  }

  Future<void> setLyricsLineStaggerMs(
    int ms, {
    WindChimeUiMode? targetMode,
  }) async {
    final target = targetMode ?? state.uiMode;
    final clamped = ms.clamp(
      UiPrefsState.minLyricsLineStaggerMs,
      UiPrefsState.maxLyricsLineStaggerMs,
    );
    if (state.prefsFor(target).lyricsLineStaggerMs == clamped) return;
    state = state.copyWithThemePrefs(
      target,
      (t) => t.copyWith(lyricsLineStaggerMs: clamped),
    );
    await _persistSetting(
      UiPrefsState.themeKey(target, 'lyrics_line_stagger_ms'),
      '$clamped',
    );
  }

  Future<void> markOnboardingDone() async {
    state = state.copyWith(onboardingDone: true);
    await _persistSetting('app.onboarding_done', 'true');
  }

  Future<void> setAccentColor(
    Color color, {
    WindChimeUiMode? targetMode,
  }) async {
    final target = targetMode ?? state.uiMode;
    state = state.copyWithThemePrefs(
      target,
      (t) => t.copyWith(accentColor: color),
    );
    final hex =
        '#${color.toARGB32().toRadixString(16).padLeft(8, '0').substring(2).toUpperCase()}';
    await _persistSetting(UiPrefsState.themeKey(target, 'active_color'), hex);
  }

  Future<void> resetAccentColor({WindChimeUiMode? targetMode}) =>
      setAccentColor(kWindChimeSakuraPink, targetMode: targetMode);

  Future<void> setAccentFromCover(
    bool enabled, {
    WindChimeUiMode? targetMode,
  }) async {
    final target = targetMode ?? state.uiMode;
    if (state.prefsFor(target).accentFromCover == enabled) return;
    state = state.copyWithThemePrefs(
      target,
      (t) => t.copyWith(accentFromCover: enabled),
    );
    await _persistSetting(
      UiPrefsState.themeKey(target, 'accent_from_cover'),
      enabled ? 'true' : 'false',
    );
  }

  Future<void> setFontDisplayMode(
    FontDisplayMode mode, {
    WindChimeUiMode? targetMode,
  }) async {
    final target = targetMode ?? state.uiMode;
    if (state.prefsFor(target).fontDisplayMode == mode) return;
    state = state.copyWithThemePrefs(
      target,
      (t) => t.copyWith(fontDisplayMode: mode),
    );
    await _persistSetting(
      UiPrefsState.themeKey(target, 'font_display_mode'),
      mode.key,
    );
  }

  Future<void> setProgressDragMode(
    ProgressDragMode mode, {
    WindChimeUiMode? targetMode,
  }) async {
    final target = targetMode ?? state.uiMode;
    if (state.prefsFor(target).progressDragMode == mode) return;
    state = state.copyWithThemePrefs(
      target,
      (t) => t.copyWith(progressDragMode: mode),
    );
    await _persistSetting(
      UiPrefsState.themeKey(target, 'progress_drag_mode'),
      mode.key,
    );
  }

  Future<void> setProgressShowAudioInfo(
    bool enabled, {
    WindChimeUiMode? targetMode,
  }) async {
    final target = targetMode ?? state.uiMode;
    if (state.prefsFor(target).progressShowAudioInfo == enabled) return;
    state = state.copyWithThemePrefs(
      target,
      (t) => t.copyWith(progressShowAudioInfo: enabled),
    );
    await _persistSetting(
      UiPrefsState.themeKey(target, 'progress_show_audio_info'),
      enabled ? 'true' : 'false',
    );
  }

  Future<void> setTapCoverToggleLyrics(
    bool enabled, {
    WindChimeUiMode? targetMode,
  }) async {
    final target = targetMode ?? state.uiMode;
    if (state.prefsFor(target).tapCoverToggleLyrics == enabled) return;
    state = state.copyWithThemePrefs(
      target,
      (t) => t.copyWith(tapCoverToggleLyrics: enabled),
    );
    await _persistSetting(
      UiPrefsState.themeKey(target, 'tap_cover_toggle_lyrics'),
      enabled ? 'true' : 'false',
    );
  }

  Future<void> setCoverSwipeAction(
    CoverSwipeAction action, {
    WindChimeUiMode? targetMode,
  }) async {
    final target = targetMode ?? state.uiMode;
    if (state.prefsFor(target).coverSwipeAction == action) return;
    state = state.copyWithThemePrefs(
      target,
      (t) => t.copyWith(coverSwipeAction: action),
    );
    await _persistSetting(
      UiPrefsState.themeKey(target, 'cover_swipe_action'),
      action.key,
    );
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

  void setBlurIntensityPreview(
    double sigma, {
    WindChimeUiMode? targetMode,
  }) {
    final target = targetMode ?? state.uiMode;
    state = state.copyWithThemePrefs(
      target,
      (t) => t.copyWith(blurIntensity: sigma.clamp(0.0, 50.0)),
    );
  }

  Future<void> commitBlurIntensity(
    double sigma, {
    WindChimeUiMode? targetMode,
  }) async {
    final target = targetMode ?? state.uiMode;
    final clamped = sigma.clamp(0.0, 50.0);
    state = state.copyWithThemePrefs(
      target,
      (t) => t.copyWith(blurIntensity: clamped),
    );
    await _persistSetting(
      UiPrefsState.themeKey(target, 'blur_intensity'),
      clamped.toStringAsFixed(0),
    );
  }

  Future<void> setButtonHighlight(
    bool enabled, {
    WindChimeUiMode? targetMode,
  }) async {
    final target = targetMode ?? state.uiMode;
    state = state.copyWithThemePrefs(
      target,
      (t) => t.copyWith(buttonHighlightEnabled: enabled),
    );
    await _persistSetting(
      UiPrefsState.themeKey(target, 'button_highlight'),
      enabled ? 'true' : 'false',
    );
  }

  /// Toggles visibility of a library tab for [targetMode] (or active theme),
  /// strictly enforcing >= 1 visible tab (doc/06 B7).
  Future<bool> toggleLibraryTab(
    LibraryTabId id,
    bool enabled, {
    WindChimeUiMode? targetMode,
  }) async {
    final target = targetMode ?? state.uiMode;
    final currentTabs = state.prefsFor(target).tabs;
    if (!enabled) {
      final enabledCount = currentTabs.where((t) => t.enabled).length;
      if (enabledCount <= 1) {
        return false;
      }
    }
    final next = currentTabs
        .map((t) => t.id == id ? t.copyWith(enabled: enabled) : t)
        .toList(growable: false);
    state = state.copyWithThemePrefs(target, (t) => t.copyWith(tabs: next));
    await _persistSetting(
      UiPrefsState.themeKey(target, 'library_tabs'),
      _encodeTabsConfig(next),
    );
    return true;
  }

  Future<void> reorderLibraryTabs(
    int oldIndex,
    int newIndex, {
    WindChimeUiMode? targetMode,
  }) async {
    final target = targetMode ?? state.uiMode;
    final next = List<LibraryTabEntry>.of(state.prefsFor(target).tabs);
    if (oldIndex < 0 || oldIndex >= next.length) return;
    final item = next.removeAt(oldIndex);
    final targetIdx = newIndex.clamp(0, next.length);
    next.insert(targetIdx, item);
    state = state.copyWithThemePrefs(
      target,
      (t) => t.copyWith(tabs: List<LibraryTabEntry>.unmodifiable(next)),
    );
    await _persistSetting(
      UiPrefsState.themeKey(target, 'library_tabs'),
      _encodeTabsConfig(next),
    );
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
