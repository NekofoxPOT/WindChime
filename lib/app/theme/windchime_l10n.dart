import 'dart:ui';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:windchime/app/state/windchime_state.dart';
import 'package:windchime/app/theme/windchime_copywriting.dart';
import 'package:windchime/src/rust/api/dto.dart';

/// Supported application UI languages (persisted in SQLite `app_kv` under `ui.language`).
enum WindChimeLanguage {
  zh('zh', '中文'),
  en('en', 'English');

  const WindChimeLanguage(this.code, this.nativeLabel);

  final String code;
  final String nativeLabel;

  static WindChimeLanguage fromCode(String? raw) {
    final normalized = raw?.trim().toLowerCase();
    if (normalized == 'en' || normalized?.startsWith('en_') == true || normalized?.startsWith('en-') == true) {
      return WindChimeLanguage.en;
    }
    return WindChimeLanguage.zh;
  }

  static WindChimeLanguage detectSystemDefault() {
    final code = PlatformDispatcher.instance.locale.languageCode.toLowerCase();
    return code == 'en' ? WindChimeLanguage.en : WindChimeLanguage.zh;
  }
}

/// Strongly-typed bilingual (`zh` / `en`) localization table for WindChime (铃音).
///
/// Brand naming rule (AGENTS.md):
/// - Chinese mode displays `铃音`
/// - English mode displays `WindChime`
class WindChimeL10n {
  const WindChimeL10n(this.language);

  final WindChimeLanguage language;

  bool get isEn => language == WindChimeLanguage.en;

  // Brand name (strict rule: zh = 铃音, en = WindChime)
  String get appName => isEn ? WindChimeCopy.appNameEn : WindChimeCopy.appNameCn;

  // Navigation & Semantics
  String get navQueue => isEn ? 'Queue' : '播放队列';
  String get navPlayer => isEn ? 'Player' : '播放';
  String get navLibrary => isEn ? 'Library' : '曲库';
  String get navSettings => isEn ? 'Settings' : '设置';
  String get back => isEn ? 'Back' : '返回';
  String get cancel => isEn ? 'Cancel' : '取消';
  String get confirm => isEn ? 'Confirm' : '确认';
  String get add => isEn ? 'Add' : '添加';

  // Player Page
  String get unknownTrack => isEn ? 'Unknown Track' : '未知歌曲';
  String get unknownArtist => isEn ? 'Unknown Artist' : '未知歌手';
  String get unknownAlbum => isEn ? 'Unknown Album' : '未知专辑';
  String get unknownAlbumArtist => isEn ? 'Unknown Album Artist' : '未知专辑作家';
  String get unknownGenre => isEn ? 'Unknown Genre' : '未知流派';
  String get prevTrack => isEn ? 'Previous' : '上一首';
  String get nextTrack => isEn ? 'Next' : '下一首';
  String get play => isEn ? 'Play' : '播放';
  String get pause => isEn ? 'Pause' : '暂停';
  String get like => isEn ? 'Like' : '喜欢';
  String get unlike => isEn ? 'Unlike' : '取消喜欢';
  String get sleepTimer => isEn ? 'Sleep Timer' : '睡眠定时';

  String playModeLabel(PlayModeDto mode) {
    return switch (mode) {
      PlayModeDto.listLoop => isEn ? 'Repeat All' : '列表循环',
      PlayModeDto.singleLoop => isEn ? 'Repeat One' : '单曲循环',
      PlayModeDto.shuffle => isEn ? 'Shuffle' : '随机',
      PlayModeDto.sequential => isEn ? 'Stop After List' : '列表停止',
    };
  }

  // Sleep Timer Modal
  String remainingTime(String formatted) =>
      isEn ? 'Remaining $formatted' : '剩余 $formatted';
  String get hours => isEn ? 'Hours' : '小时';
  String get minutes => isEn ? 'Minutes' : '分钟';
  String get startTimer => isEn ? 'Start' : '开始计时';
  String get cancelTimer => isEn ? 'Stop Timer' : '取消定时';
  String get stopAfterCurrentTrack =>
      isEn ? 'Stop after current track finishes.' : '播放完最后一首歌后再停止。';
  String get selectPositiveDuration =>
      isEn ? 'Please select a duration greater than 0 min' : '请先选择一个大于 0 分钟的定时哦';

  // Queue Page
  String get playlistHeaderTitle => isEn ? 'Playlist' : '播放列表';
  String get locatePlayingTrack => isEn ? 'Locate current track' : '定位当前播放歌曲';
  String get emptyQueuePrompt =>
      isEn ? 'Queue is empty — pick a song in Library ~' : '队列里还没有歌曲，去曲库挑一首吧 ~';
  String get loadingQueueItem => isEn ? 'Loading...' : '加载中...';

  // Library Page
  String get libraryHeaderTitle => isEn ? 'Files' : '文件浏览';
  String get libraryTabSettings => isEn ? 'Tab Options' : '分类栏设置';
  String get listOptions => isEn ? 'List Options' : '列表选项';
  String get backToMenu => isEn ? 'Back to menu' : '返回菜单';
  String get keepAtLeastOneTab =>
      isEn ? 'Keep at least one visible tab' : '至少保留一个可见分类哦';
  String get musicRootDir => isEn ? 'Music Root' : '音乐根目录';
  String get returnParentDir => isEn ? 'Parent folder' : '返回上一级目录';
  String returnToTab(String tabLabel) => isEn ? 'Back to $tabLabel' : '返回$tabLabel';
  String trackCountLabel(int count) => isEn ? '$count tracks' : '$count 首';
  String groupCountLabel(int count) => isEn ? '$count' : '$count';
  String get noTracksTitle => isEn ? 'No Songs Yet' : '暂无歌曲';
  String get noTracksHint => isEn
      ? 'Add a local music folder in Settings\nand run a library scan first'
      : '请先在设置页添加本地音乐文件夹\n并进行一次数据库扫描';
  String get goToAddFolders => isEn ? 'Manage Music Folders' : '前往添加音乐文件夹';
  String libraryLoadFailed(String err) =>
      isEn ? 'Failed to load library: $err' : '曲库加载失败：$err';
  String scanningProgress(int scanned, int total, String currentFile) => isEn
      ? 'Scanning $scanned/${total > 0 ? total : "?"}  $currentFile'
      : '扫描中 $scanned/${total > 0 ? total : "?"}  $currentFile';
  String get trackDetailsLabel => isEn ? 'Track details' : '曲目详情';

  String libraryTabLabel(LibraryTabId id) {
    return switch (id) {
      LibraryTabId.all => isEn ? 'All Songs' : '所有歌曲',
      LibraryTabId.folders => isEn ? 'Folders' : '文件夹',
      LibraryTabId.externalTracks => isEn ? 'External' : '外部歌曲',
      LibraryTabId.favorites => isEn ? 'Favorites' : '我的喜欢',
      LibraryTabId.artists => isEn ? 'Artists' : '歌手',
      LibraryTabId.albums => isEn ? 'Albums' : '专辑',
      LibraryTabId.albumArtists => isEn ? 'Album Artists' : '专辑歌手',
      LibraryTabId.genres => isEn ? 'Genres' : '流派',
      LibraryTabId.hiRes => 'Hi-Res',
      LibraryTabId.dsd => 'DSD',
      LibraryTabId.playlists => isEn ? 'Playlists' : '播放列表',
    };
  }

  // Track Detail Card Overlay
  String get loadingMetadata => isEn ? 'Loading metadata...' : '正在加载曲目信息...';
  String loadMetadataFailed(String err) =>
      isEn ? 'Failed to load: $err' : '加载失败：$err';
  String get trackNotFound => isEn ? 'Track not found' : '未找到该曲目信息';
  String get metaArtist => isEn ? 'Artist' : '歌手';
  String get metaAlbum => isEn ? 'Album' : '专辑';
  String get metaAlbumArtist => isEn ? 'Album Artist' : '专辑作者';
  String get metaGenre => isEn ? 'Genre' : '流派';
  String get metaFileName => isEn ? 'File' : '文件名';
  String get metaFormat => isEn ? 'Format' : '类型';
  String get metaChannels => isEn ? 'Channels' : '声道';
  String get metaSampleRate => isEn ? 'Sample Rate' : '采样率';
  String get metaBitDepth => isEn ? 'Bit Depth' : '位深';
  String get metaBitrate => isEn ? 'Bitrate' : '码率';
  String get metaDuration => isEn ? 'Duration' : '时长';

  // Settings Hub & Subpages
  String get settingsTitle => isEn ? 'Settings' : '设置';
  String get uiAppearanceTitle => isEn ? 'UI Appearance' : 'UI 外观设置';
  String get audioDiagnosticsTitle => isEn ? 'Audio & Diagnostics' : '音频与诊断';
  String get folderManagerTitle => isEn ? 'Library Folders' : '曲库文件夹管理';
  String get folderManagerSubtitle =>
      isEn ? 'Manage local music folders & scan library' : '管理本地音乐目录与曲库扫描';
  String get languageTitle => isEn ? 'Language' : '语言 / Language';
  String get languageSubtitle =>
      isEn ? 'Chinese / English UI' : '切换中文与英文界面';
  String get aboutTitle => isEn ? 'About WindChime' : '关于铃音';
  String get aboutSlogan =>
      isEn ? 'Just a music player, nothing much to say.' : WindChimeCopy.pageAboutSlogan;
  String get aboutCredits => isEn
      ? 'Build with "Nekofox POT" and "Nekofox LIN"'
      : '笙尘 x 洛铃 共同制作';
  String get communityLabel =>
      isEn ? 'Join Community' : WindChimeCopy.menuCommunity;
  String get communitySubtitle =>
      isEn ? 'QQ Group: ${WindChimeCopy.qqGroupNumber}' : 'QQ 群：${WindChimeCopy.qqGroupNumber}';
  String get projectRepoLabel => isEn ? 'Project Repository' : '访问项目地址';
  String get projectRepoSubtitle => 'github.com/NekofoxPOT/WindChime';
  String get donateSnackLabel => isEn ? 'Buy Us a Snack' : '讨点吃的';
  String get donateSnackMessage => isEn
      ? 'Haven\'t bought a begging bowl yet — keep the money for yourself.'
      : '还没买乞讨碗，先把钱留给自己。';
  String get qqGroupCopiedToast => isEn
      ? 'QQ group ${WindChimeCopy.qqGroupNumber} copied to clipboard'
      : '未检测到 QQ，已复制群号 ${WindChimeCopy.qqGroupNumber}';
  String get linkOpenFailedToast => isEn
      ? 'Could not open link — copied to clipboard'
      : '无法打开链接，已复制到剪贴板';

  // Reset App
  String get resetAppTitle => isEn ? 'Reset App' : '重置软件';
  String get resetAppSubtitle => isEn
      ? 'Clear all caches, library data & preferences'
      : '清除所有缓存、曲库数据与设置并回到初始状态';
  String get confirmResetAppTitle =>
      isEn ? 'Reset WindChime?' : '确认重置软件？';
  String get confirmResetAppMessage => isEn
      ? 'All music folders, cached covers, playlists, playback history, and preferences will be erased to fresh-install defaults. Your local audio files will NOT be touched.'
      : '将清除所有音乐目录记录、封面缓存、播放列表、播放进度与个性化设置并恢复到刚安装的初始状态（不会删除本地音频文件）。';
  String get confirmResetAppAction => isEn ? 'Reset Now' : '确认重置';
  String get resetAppDoneToast =>
      isEn ? 'App reset to initial state' : '软件已重置为初始状态';
  String resetAppFailedToast(String err) =>
      isEn ? 'Reset failed: $err' : '重置失败：$err';

  // UI Appearance
  String get buttonHighlightTitle => isEn ? 'Button Press Highlight' : '允许图标点击高亮';
  String get buttonHighlightSubtitle => isEn
      ? 'Glow with accent color when pressing controls'
      : '按下按键时瞬间绽放主题强调色光晕';
  String get accentColorTitle => isEn ? 'Theme Accent Color' : '修改主题色';
  String get accentColorSubtitle =>
      isEn ? 'HSV color picker & cover dominant swatches' : '支持 HSV 拾色与当前封面三分主色';
  String get blurIntensityTitle => isEn ? 'Background Blur' : '背景模糊度';
  String blurIntensitySubtitle(double blur) => blur <= 10
      ? (isEn
            ? 'Secondary frosted glass enabled for readability'
            : '已自动启用二级局部毛玻璃保护可读性')
      : (isEn ? 'Adjust fullscreen album cover backdrop blur' : '调节全屏专辑封面氛围模糊强度');
  String get blurClearLabel => isEn ? '0px Sharp' : '0px 清晰';
  String get blurAmbientLabel => isEn ? '50px Ambient' : '50px 氛围';

  // HSV Color Picker
  String get colorPickerTitle => isEn ? 'Accent Color' : '主题强调色';
  String get coverSwatchesTitle =>
      isEn ? 'Cover Dominant Swatches & Sakura Pink' : '当前封面三分推荐色 & 樱花粉';
  String get defaultSwatchesTitle =>
      isEn ? 'Recommended Swatches (Sakura Pink)' : '推荐色板（樱花粉）';
  String get resetDefaultColor => isEn ? 'Reset Default' : '恢复默认';
  String get applyAccentColor => isEn ? 'Apply Color' : '应用主题色';

  // Audio Diagnostics
  String get engineLiveStatusTitle =>
      isEn ? 'WindChime Rust Audio Engine Status' : '铃音 Rust 音频引擎实时状态';
  String get activeOutputBackend => isEn ? 'Active Output Backend' : '当前输出后端';
  String get notInitialized => isEn ? 'Uninitialized' : '未初始化';
  String get sourceSampleRate => isEn ? 'Source Sample Rate' : '源文件采样率';
  String get actualOutputSampleRate =>
      isEn ? 'Actual Output Sample Rate (D8)' : '设备真实输出采样率 (D8)';
  String get xrunCount => isEn ? 'Realtime Underruns (xrun)' : '实时回调欠载 (xrun)';
  String get notifRebuildCount =>
      isEn ? 'Notification Rebuilds' : '前台通知重建次数 (节流检验)';
  String get backendFallbackTitle => isEn ? 'Output Backend Fallback' : '高级输出后端回退';
  String get backendFallbackHint => isEn
      ? 'AAudio low-latency is preferred by default; switch if older devices have compatibility issues.'
      : '默认自动优先使用 AAudio 低延迟通道，如遇老机型蓝牙兼容性问题可手动回退。';
  String backendOptionLabel(AudioBackendPreferenceDto opt) {
    return switch (opt) {
      AudioBackendPreferenceDto.auto => isEn ? 'Auto' : '自动推荐',
      AudioBackendPreferenceDto.aAudio => 'AAudio',
      AudioBackendPreferenceDto.openSlEs => 'OpenSL ES',
      AudioBackendPreferenceDto.audioTrack => 'AudioTrack',
    };
  }

  // Folder Manager & Integrated Scan
  String get quickScan => isEn ? 'Quick Scan' : '快速扫描';
  String get fullRescan => isEn ? 'Full Rescan' : '完整扫描';
  String scanningCount(int scanned, int total) =>
      isEn ? 'Scanning $scanned/$total...' : '扫描中 $scanned/$total...';
  String rebuildingCount(int scanned, int total) =>
      isEn ? 'Rebuilding $scanned/$total...' : '重建中 $scanned/$total...';
  String get confirmFullRescanTitle =>
      isEn ? 'Start Full Rescan?' : '确认完整扫描曲库？';
  String get confirmFullRescanMessage => isEn
      ? 'All metadata and cover caches will be re-extracted. This may take a few seconds for large libraries.'
      : '将重新提取全部音乐文件的元数据与封面缓存，曲库较大时可能需要数秒。';
  String get confirmFullRescanAction => isEn ? 'Start Rescan' : '开始完整扫描';
  String get pickLocalFolder => isEn ? 'Choose Local Folder' : '选择本地文件夹';
  String get manualPathHint => isEn
      ? 'Enter folder path (e.g. /storage/emulated/0/Music)'
      : '手动输入目录路径（如 /storage/emulated/0/Music）';
  String configuredFoldersHeader(int count) =>
      isEn ? 'Configured Music Folders ($count)' : '已配置的音乐目录 ($count)';
  String get noConfiguredFolders =>
      isEn ? 'No music folders added yet' : '暂未添加任何音乐目录';
  String folderAddedToast(String name) =>
      isEn ? 'Added folder: $name, scanning…' : '已添加目录：$name，正在自动扫描…';
  String folderAddFailedToast(String err) =>
      isEn ? 'Cannot add folder: $err' : '添加目录失败：$err';
  String folderRemovedToast(String name) =>
      isEn ? 'Removed folder: $name' : '已移除目录：$name';
  String scanStartFailedToast(String err) =>
      isEn ? 'Failed to start scan: $err' : '启动扫描失败：$err';
  String get folderPickerUnresolvedToast => isEn
      ? 'Could not resolve this folder path; please enter the path manually'
      : '无法解析该目录路径，请使用下方手动路径输入';
  String get removeFolderSemantic => isEn ? 'Remove folder' : '移除目录';

  /// Formats Rust [ApiError] into crisp localized human-readable messages instead of
  /// raw Dart `Instance of 'ApiError'`.
  String formatError(Object err) {
    if (err is ApiError) {
      return switch (err.code) {
        ApiErrorCode.notFound =>
          isEn ? 'Directory does not exist' : '目录不存在',
        ApiErrorCode.permissionDenied =>
          isEn ? 'Permission denied for this directory' : '无权访问该目录',
        ApiErrorCode.invalidArgument =>
          isEn ? 'Invalid folder path' : '路径无效或不是文件夹',
        ApiErrorCode.notInitialized =>
          isEn ? 'Audio engine is still initializing' : '引擎尚未初始化完成',
        _ => err.message.trim().isNotEmpty ? err.message.trim() : err.code.name,
      };
    }
    return err.toString();
  }

  // Localizes Rust placeholder metadata strings when UI is in English
  String localizeArtist(String? raw) {
    final s = raw?.trim() ?? '';
    if (s.isEmpty || s == '未知歌手') return unknownArtist;
    return s;
  }

  String localizeAlbum(String? raw) {
    final s = raw?.trim() ?? '';
    if (s.isEmpty || s == '未知专辑') return unknownAlbum;
    return s;
  }

  String localizeAlbumArtist(String? raw) {
    final s = raw?.trim() ?? '';
    if (s.isEmpty || s == '未知专辑作家' || s == '未知歌手') {
      return s == '未知歌手' ? unknownArtist : unknownAlbumArtist;
    }
    return s;
  }

  String localizeGenre(String? raw) {
    final s = raw?.trim() ?? '';
    if (s.isEmpty || s == '未知流派') return unknownGenre;
    return s;
  }

  String localizeGroupTitle(LibraryTabId tab, String raw) {
    return switch (tab) {
      LibraryTabId.artists => localizeArtist(raw),
      LibraryTabId.albums => localizeAlbum(raw),
      LibraryTabId.albumArtists => localizeAlbumArtist(raw),
      LibraryTabId.genres => localizeGenre(raw),
      _ => raw,
    };
  }

  // Bilingual Cat-Fox Toast Dictionary
  String messageForToast(ToastEvent event) {
    if (!isEn) {
      return WindChimeCopy.messageForToast(event);
    }
    final base = switch (event.code) {
      ToastCodeDto.circuitBreakerTripped =>
        'Too many failures in a row ΩДΩ taking a break!',
      ToastCodeDto.trackLoadFailedSkipping =>
        'Track failed to load (੭ ᐕ)੭? Skipping in 1s.',
      ToastCodeDto.wrappedToStart => 'Back to the start! _(:3 ⌒ﾞ)_',
      ToastCodeDto.wrappedToEnd => 'Back to the end! (ゝ∀･)',
      ToastCodeDto.listPlaybackFinished =>
        'Finished the last track! ξ( ✿＞◡❛)',
      ToastCodeDto.sleepTimerPaused => 'Sleep timer paused playback ╮(′～‵〞)╭',
      ToastCodeDto.sleepTimerStopAfterCurrent =>
        'Will rest after this track ╮(′～‵〞)╭',
      ToastCodeDto.unsupportedFormatDst =>
        'Compressed DST is unsupported, skipped (੭ ᐕ)੭',
      ToastCodeDto.scanCompleted => 'Scan complete!',
      ToastCodeDto.migrationCompleted => 'Legacy data migrated!',
    };
    final detail = event.detail?.trim();
    if (detail != null &&
        detail.isNotEmpty &&
        event.code == ToastCodeDto.scanCompleted) {
      return '$base $detail';
    }
    return base;
  }
}

/// Reactive provider exposing current [WindChimeL10n] for all screens.
final windChimeL10nProvider = Provider<WindChimeL10n>((ref) {
  final lang = ref.watch(uiPrefsProvider.select((s) => s.language));
  return WindChimeL10n(lang);
});
