import 'dart:ui';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:windchime/core/state/windchime_state.dart';
import 'package:windchime/core/l10n/windchime_copywriting.dart';
import 'package:windchime/core/ui_host/windchime_ui_mode.dart';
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

  // Multi-theme UI host modes (D14)
  String uiThemeModeLabel(WindChimeUiMode mode) {
    return switch (mode) {
      WindChimeUiMode.fluid => isEn ? 'Fluid' : '液态',
      WindChimeUiMode.native => isEn ? 'Native' : '简约',
      WindChimeUiMode.agile => isEn ? 'Agile' : '灵动',
      WindChimeUiMode.web => isEn ? 'Custom HTML' : '个性化',
    };
  }

  String get uiThemeComingSoonDesc => isEn
      ? 'This theme layout is coming soon. Please return to the Fluid UI for now.'
      : '该主题界面正在建设中，暂请先返回液态主题体验完整功能。';
  String get uiThemeWebComingSoonDesc => isEn
      ? 'Personalized HTML theme host is reserved and not yet enabled in this version.'
      : '个性化 HTML 主题容器已预留接口与目录规范，当前版本尚未启用 WebView 运行时。';
  String get uiThemeReturnFluidBtn => isEn ? 'Back to Fluid UI' : '返回液态主题';
  String get confirmSwitchThemeBtn => isEn ? 'Confirm Switch' : '确认切换主题';
  String get themeAlreadyActiveBtn => isEn ? 'Current Theme' : '当前已启用';
  String get confirmSwitchDialogTitle => isEn ? 'Confirm Theme Switch' : '确认切换';
  String confirmSwitchDialogMessage(String themeName) => isEn
      ? 'Switch interface theme to "$themeName"?'
      : '确定将界面主题切换为「$themeName」吗？';
  String get themeCurrentBadge => isEn ? 'Active' : '当前';
  String get themePreviewSoon => isEn ? 'Coming Soon' : '敬请期待';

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
  String get lyricsEmbeddedFirst => isEn ? 'Embedded' : '内嵌优先';
  String get lyricsLrcFirst => isEn ? 'LRC First' : 'LRC优先';
  String get lyricsSourceEmbeddedBadge => isEn ? 'Tag' : '内嵌';
  String get lyricsSourceLrcBadge => 'LRC';
  String get lyricsFontSmaller => isEn ? 'Decrease lyric font size' : '减小歌词字号';
  String get lyricsFontLarger => isEn ? 'Increase lyric font size' : '增大歌词字号';
  String get lyricsNotFoundToast =>
      isEn ? 'No lyrics found for this track' : '当前歌曲暂无歌词';
  String get lyricsEmptyPlaceholder =>
      isEn ? '...Listening to the Pine Wind...' : '...静听松风寒...';
  String get lyricsUnsyncedHint => isEn ? 'Unsynced lyrics' : '纯文本歌词';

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
  String get sleepWaitingTrackEnd =>
      isEn ? 'Time up · Stopping after current track' : '计时已到 · 本曲播完后停止';

  // Progress Bar Audio Brief & PowerAmp 4-Stage Pipeline (W37 #9, D18)
  String get pipelineTitle => isEn ? 'Audio Signal Path' : '音频处理链路';
  String get pipelineStageAudio => isEn ? 'Audio Source' : '音频';
  String get pipelineStageTrack => isEn ? 'Track / DSP' : '音轨';
  String get pipelineStageOutput => isEn ? 'Output Interface' : '输出接口';
  String get pipelineStageHardware => isEn ? 'Hardware Output' : '硬件输出';
  String get pipelineResampleBypass => isEn ? 'Direct (No SRC)' : '直通（无重采样）';
  String get pipelineResampleActive => isEn ? 'Resampled (SRC)' : '重采样处理 (SRC)';
  String get pipelineGaplessOn => isEn ? 'Gapless On' : '无间隙已开启';
  String get pipelineGaplessOff => isEn ? 'Gapless Off' : '无间隙已关闭';
  String get pipelineFadeOff => isEn ? 'Fade Off' : '淡入淡出已关闭';
  String pipelineFadeOn(int ms) =>
      isEn ? 'Fade ${ms}ms' : '淡入淡出 ${ms}ms';
  String get routeSpeaker => isEn ? 'Speaker' : '扬声器';
  String get routeWired => isEn ? 'Wired Headset' : '有线耳机';
  String get routeBluetooth => isEn ? 'Bluetooth' : '蓝牙';
  String get routeUsbSystem =>
      isEn ? 'USB (System Route)' : 'USB（系统路由）';
  String get routeUsbExclusiveReservedHint =>
      isEn ? 'USB exclusive mode reserved for future release' : 'USB 独占模式将在后续版本支持';
  String get progressShowAudioInfoTitle =>
      isEn ? 'Show Audio Info on Progress Bar' : '播放进度条显示播放详情';
  String get progressDragModeTitle =>
      isEn ? 'Progress Bar Drag Mode' : '播放页进度条调节';
  String progressDragModeLabel(ProgressDragMode mode) {
    return switch (mode) {
      ProgressDragMode.absolute => isEn ? 'Absolute' : '绝对模式',
      ProgressDragMode.relative => isEn ? 'Relative' : '相对模式',
      ProgressDragMode.hybrid => isEn ? 'Hybrid (Default)' : '混合模式（默认）',
    };
  }
  String get audioFadeTitle => isEn ? 'Fade In / Out' : '淡出淡入设置';
  String get audioGaplessTitle => isEn ? 'Gapless Playback' : '切换歌曲无间隙设置';
  String get audioBufferTitle => isEn ? 'Buffer Size' : '缓冲区设置';
  String get audioSrcTitle => isEn ? 'SRC Sample Rate' : 'SRC 采样设置';
  String get audioAdvancedGroupTitle => isEn ? 'Advanced Settings' : '高级设置';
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
  String get shuffleQueueSemantic => isEn ? 'Shuffle queue' : '一键打乱播放列表';
  String get shuffleLockedSemantic =>
      isEn ? 'Auto-shuffle locked' : '已锁定载入自动打乱';
  String get queueShuffledToast => isEn ? 'Queue shuffled' : '已打乱当前播放列表';
  String get queueShuffleInsufficientToast =>
      isEn ? 'Not enough tracks to shuffle' : '歌曲数量不足，无法打乱';
  String get shuffleLockEnabledToast =>
      isEn ? 'Auto-shuffle locked for new playlists' : '已锁定：载入新列表时自动打乱';
  String get shuffleLockDisabledToast =>
      isEn ? 'Auto-shuffle unlocked' : '已解除自动打乱锁定';
  String get emptyQueuePrompt =>
      isEn ? 'Queue is empty — pick a song in Library ~' : '队列里还没有歌曲，去曲库挑一首吧 ~';
  String get loadingQueueItem => isEn ? 'Loading...' : '加载中...';

  // Library Page
  String get libraryHeaderTitle => isEn ? 'Files' : '文件浏览';
  String get searchLibrarySemantic => isEn ? 'Search library' : '搜索曲库';
  String get searchInputHint =>
      isEn ? 'Search songs, albums, artists…' : '搜索歌曲、专辑、歌手、歌单…';
  String get searchEmptyPromptTitle => isEn ? 'Search Local Library' : '搜索本地曲库';
  String get searchEmptyPromptHint => isEn
      ? 'Type to search songs, playlists, albums, artists, genres & folders instantly'
      : '键入关键词即可实时分类搜索单曲、播放列表、专辑、歌手与文件夹';
  String get searchNoResults => isEn ? 'No matching results' : '未找到相关结果';
  String get searchSectionTracks => isEn ? 'Songs' : '单曲';
  String get searchFromAllSongs => isEn ? 'From All Songs' : '来自 所有歌曲';
  String get searchFromPlaylist => isEn ? 'From Playlists' : '来自 播放列表';
  String get searchFromAlbum => isEn ? 'From Albums' : '来自 专辑';
  String get searchFromArtist => isEn ? 'From Artists' : '来自 歌手';
  String get searchFromGenre => isEn ? 'From Genres' : '来自 流派';
  String get searchFromFolder => isEn ? 'From Folders' : '来自 文件夹';
  String searchFromLabel(String name) =>
      isEn ? 'From $name' : '来自 $name';
  String searchFromNamedScope(String scope, String name) =>
      isEn ? 'From $scope · $name' : '来自 $scope · $name';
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
  String get noFavoritesTitle => isEn ? 'No Favorite Songs Yet' : '还没有喜欢的歌曲';
  String get noFavoritesHint => isEn
      ? 'Tap the heart on the Player page\nand your favorites will appear here ~'
      : '在播放页点亮小心心，\n喜欢的歌曲就会出现在这里 ~';
  String get noPlaylistsTitle => isEn ? 'No Playlists Yet' : '暂无播放列表';
  String get noPlaylistsHint => isEn
      ? '.m3u / .m3u8 playlists in your music folders\nwill appear here after scanning ~'
      : '曲库目录下的 .m3u / .m3u8 播放列表\n扫描后会自动出现在这里 ~';
  String get emptyPlaylistTitle => isEn ? 'Playlist Is Empty' : '播放列表为空';
  String get emptyPlaylistHint => isEn
      ? 'No playable tracks found in this playlist'
      : '该播放列表里还没有可播放的歌曲';
  String get noHiResTitle => isEn ? 'No Hi-Res Tracks Yet' : '暂无 Hi-Res 歌曲';
  String get noHiResHint => isEn
      ? 'Audio tracks above 48kHz or 24-bit\nwill be grouped here automatically'
      : '曲库中采样率 > 48kHz 或 24bit 及以上的\n高解析歌曲会自动归类到这里';
  String get noDsdTitle => isEn ? 'No DSD Tracks Yet' : '暂无 DSD 歌曲';
  String get noDsdHint => isEn
      ? 'Native .dsf / .dff DSD tracks\nwill be grouped here automatically'
      : '曲库中的 .dsf / .dff 格式 DSD 歌曲\n会自动归类到这里';
  String get emptyGroupHint =>
      isEn ? 'There are no songs in this folder or group' : '当前目录或分组里还没有歌曲';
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

  // Track Detail 2-2-1 Actions (W34 #6)
  String get actionAppendToQueue => isEn ? 'Add to End' : '添加到列表末尾';
  String get actionPlayNext => isEn ? 'Play Next' : '下一首播放';
  String get actionShareTrack => isEn ? 'Share' : '分享歌曲';
  String get actionAddToPlaylist => isEn ? 'Add to List' : '添加歌曲';
  String get actionDeleteTrack => isEn ? 'Delete Song' : '删除歌曲';
  String get appendedToQueueToast => isEn ? 'Added to end of queue' : '已添加到列表末尾';
  String get insertedPlayNextToast => isEn ? 'Scheduled to play next' : '已加入下一首播放';
  String get shareUnavailableToast => isEn ? 'No shareable file found' : '未找到可分享的歌曲文件';
  String get pickPlaylistTitle => isEn ? 'Add to Playlist' : '添加到播放列表';
  String get quickCreatePlaylistHint => isEn ? 'New playlist name' : '新建播放列表名称';
  String get createAndAddBtn => isEn ? 'Create & Add' : '新建并添加';
  String addedToPlaylistToast(String name) =>
      isEn ? 'Added to "$name"' : '已添加到「$name」';
  String trackAlreadyInPlaylistToast(String name) =>
      isEn ? 'Already in "$name"' : '歌曲已在「$name」中';
  String get confirmDeleteTrackTitle => isEn ? 'Delete Song File?' : '确认删除歌曲？';
  String confirmDeleteTrackMessage(String title) => isEn
      ? 'Permanently delete "$title" from disk (including same-directory .lrc if present)? This cannot be undone.'
      : '将永久删除本地源文件「$title」（若同目录有同名 .lrc 歌词文件也会一并删除），此操作无法恢复。';
  String get confirmDeleteTrackAction => isEn ? 'Delete Permanently' : '永久删除';
  String trackDeletedToast(bool withLrc) => withLrc
      ? (isEn ? 'Deleted song & .lrc file' : '已删除歌曲及对应 .lrc 文件')
      : (isEn ? 'Deleted song file' : '已删除歌曲文件');

  // Internal / External Playlists (W34 #7)
  String get internalPlaylistsSection => isEn ? 'Internal Playlists' : '内部播放列表';
  String get externalPlaylistsSection => isEn ? 'External Playlists' : '外部播放列表';
  String playlistFromSource(String source) => isEn ? 'From $source' : '来自 $source';
  String get createPlaylistBtn => isEn ? 'Create Playlist' : '创建播放列表';
  String get createPlaylistTitle => isEn ? 'Create Playlist' : '创建播放列表';
  String get playlistNameHint => isEn ? 'Enter playlist name' : '输入播放列表名称';
  String get playlistNameEmptyToast =>
      isEn ? 'Please enter a playlist name' : '请输入播放列表名称';
  String get createBtn => isEn ? 'Create' : '创建';
  String get importPlaylistBtn => isEn ? 'Import Playlist' : '导入播放列表';
  String playlistCreatedToast(String name) =>
      isEn ? 'Created "$name"' : '已创建播放列表「$name」';
  String get playlistImportedInvalidToast => isEn
      ? 'Only .m3u / .m3u8 playlist files are supported'
      : '仅支持导入 .m3u / .m3u8 播放列表文件';
  String playlistImportedToast(String name, int matched) => isEn
      ? 'Imported "$name" ($matched tracks)'
      : '已导入「$name」（匹配 $matched 首）';
  String get playlistDetailSemantic => isEn ? 'Playlist options' : '播放列表详情';
  String get exportPlaylistBtn => isEn ? 'Export Playlist' : '导出播放列表';
  String get exportPlaylistModeTitle =>
      isEn ? 'Export Format (.m3u)' : '导出播放列表 (.m3u)';
  String get exportPlaylistRelativeBtn =>
      isEn ? 'Relative Paths (.m3u)' : '相对路径 (.m3u)';
  String get exportPlaylistAbsoluteBtn =>
      isEn ? 'Absolute Paths (.m3u)' : '绝对路径 (.m3u)';
  String get renamePlaylistBtn => isEn ? 'Rename Playlist' : '重命名播放列表';
  String get deletePlaylistBtn => isEn ? 'Delete Playlist' : '删除播放列表';
  String get saveBtn => isEn ? 'Save' : '保存';
  String get playlistExportedToast => isEn ? 'Playlist exported' : '播放列表已导出';
  String get playlistExportEmptyToast =>
      isEn ? 'Playlist is empty' : '播放列表为空，无法导出';
  String get playlistRenamedToast => isEn ? 'Playlist renamed' : '播放列表已重命名';
  String get playlistDeletedToast => isEn ? 'Playlist deleted' : '播放列表已删除';
  String get confirmDeletePlaylistTitle =>
      isEn ? 'Delete Playlist?' : '确认删除播放列表？';
  String confirmDeletePlaylistMessage(String name) => isEn
      ? 'Remove playlist "$name"? Local audio files will NOT be deleted.'
      : '将删除内部播放列表「$name」（不会删除本地音频文件）。';

  // Settings Hub & Subpages
  String get settingsTitle => isEn ? 'Settings' : '设置';
  String get changeAvatarSemantic => isEn ? 'Change avatar photo' : '更换头像';
  String get avatarUpdatedToast => isEn ? 'Avatar updated' : '头像已更新';
  String get avatarResetToast =>
      isEn ? 'Restored default icon' : '已恢复默认设置图标';
  String get resetAvatarTitle => isEn ? 'Restore Default Icon?' : '恢复默认设置图标？';
  String get resetAvatarMessage => isEn
      ? 'Remove your custom avatar photo and restore the default settings icon.'
      : '将移除自定义头像图片，并恢复为默认齿轮图标。';
  String get resetAvatarConfirm => isEn ? 'Restore' : '恢复默认';
  String get avatarCropTitle => isEn ? 'Crop Avatar (1:1)' : '裁切头像 (1:1)';
  String get avatarCropHint =>
      isEn ? 'Drag or pinch to frame 1:1 area' : '拖动或双指缩放调整 1:1 裁切区域';
  String get avatarCropReset => isEn ? 'Reset' : '重置';
  String get avatarCropConfirm => isEn ? 'Apply' : '完成裁切';
  String get avatarCropFailedToast =>
      isEn ? 'Failed to save cropped avatar' : '头像裁切保存失败';
  String get uiAppearanceTitle => isEn ? 'UI Settings' : 'UI 设置';
  String get audioDiagnosticsTitle => isEn ? 'Audio Settings' : '音频设置';
  String get switchThemeTitle => isEn ? 'Switch Theme' : '切换主题';
  String get switchThemeSubtitle =>
      isEn ? 'Choose active interface style' : '选择当前界面风格（多主题底座已预留）';
  String get themeColorSettingsTitle => isEn ? 'Theme Color Settings' : '主题色设置';
  String get themeColorSettingsSubtitle => isEn
      ? 'Accent color, cover auto-tint, blur & font contrast'
      : '修改主题色、封面自动配色、模糊与字体显示';
  String get adjustBlurTitle => isEn ? 'Adjust Background Blur' : '调节背景模糊';
  String get playerCoverSectionTitle => isEn ? 'Playback Cover' : '播放封面';
  String get tapCoverToggleLyricsTitle =>
      isEn ? 'Tap Cover to Toggle Lyrics' : '点按封面切换歌词';
  String get tapCoverToggleLyricsSubtitle => isEn
      ? 'Cover flies up; tap outer sides of lyrics to return'
      : '点按后封面向上飞出、歌词自下而上出现；点两侧返回封面';
  String get coverSwipeActionTitle =>
      isEn ? 'Cover Horizontal Swipe' : '左右滑动专辑的功能';
  String get coverSwipeLyricsLabel => isEn ? 'Switch Lyrics' : '切换歌词';
  String get coverSwipeTrackLabel => isEn ? 'Switch Track' : '切换歌曲';
  String progressDragModeDesc(ProgressDragMode mode) {
    return switch (mode) {
      ProgressDragMode.absolute =>
        isEn
            ? 'Jump and drag directly to your finger position'
            : '进度条跟着手指绝对位置，点到哪滑动到哪',
      ProgressDragMode.relative =>
        isEn
            ? 'Seek forward/back by horizontal drag distance'
            : '进度条跟着手指相对位置，滑动多少前进后退多少',
      ProgressDragMode.hybrid =>
        isEn
            ? 'Tap for absolute jump; hold & drag for relative seek'
            : '点击使用绝对位置跳转，按住拖动使用相对微调',
    };
  }
  String get audioFadeSubtitle =>
      isEn ? 'Smooth volume ramp on play, pause, switch & seek' : '播放、暂停、切歌与跳转时平滑音量过渡';
  String get audioGaplessSubtitle => isEn
      ? 'Preload next same-rate track with 0ms gap'
      : '同采样率无缝拼接（关闭时保留 180ms 曲间停顿）';
  String audioBufferLabel(AudioBufferPresetDto preset) {
    return switch (preset) {
      AudioBufferPresetDto.lowLatency => isEn ? 'Low Latency' : '低延迟',
      AudioBufferPresetDto.balanced => isEn ? 'Balanced' : '平衡',
      AudioBufferPresetDto.stable => isEn ? 'Stable' : '稳定',
      AudioBufferPresetDto.custom => isEn ? 'Custom' : '自定义',
    };
  }
  String audioSrcLabel(AudioSrcModeDto mode) {
    return switch (mode) {
      AudioSrcModeDto.disabled => isEn ? 'Disabled' : '禁用',
      AudioSrcModeDto.fixed44K1 => '44.1kHz',
      AudioSrcModeDto.fixed48K => '48kHz',
      AudioSrcModeDto.fixed96K => '96kHz',
      AudioSrcModeDto.fixed192K => '192kHz',
    };
  }
  String get shuffleKeepCurrentFirstTitle =>
      isEn ? 'Keep Current Track First' : '打乱时将当前歌曲置顶';
  String get shuffleKeepCurrentFirstSubtitle => isEn
      ? 'When off, the active track is shuffled into the list too'
      : '关闭时当前播放歌曲也会参与随机打乱';
  String get audioBufferGroupTitle =>
      isEn ? 'Buffer & Resampling' : '播放缓冲与重采样';
  String get scanOnLaunchTitle =>
      isEn ? 'Quick Scan on Launch' : '打开软件执行快速扫描';
  String get scanOnLaunchSubtitle => isEn
      ? 'Automatically scan configured folders when starting'
      : '每次打开铃音时自动增量检查本地音乐目录';
  String folderDetailMetrics({
    required int tracks,
    required int externalPlaylists,
    required String sizeText,
  }) => isEn
      ? '$tracks tracks · $externalPlaylists ext playlists · $sizeText'
      : '$tracks 首歌曲 · $externalPlaylists 个外部播放列表 · $sizeText';
  String get softwareSettingsTitle => isEn ? 'Advanced Settings' : '高级设置';
  String get softwareSettingsSubtitle => isEn
      ? 'Backup (.nwce) import/export & factory reset'
      : '数据备份导入导出（.nwce）与恢复出厂设置';
  String get exportDataTitle => isEn ? 'Export Data' : '导出数据';
  String get exportDataSubtitle => isEn
      ? 'Save settings, favorites & playlists to .nwce'
      : '导出设置项、喜欢与内部播放列表为 .nwce 文件';
  String get importDataTitle => isEn ? 'Import Data' : '导入数据';
  String get importDataSubtitle => isEn
      ? 'Restore from a verified .nwce backup file'
      : '从 .nwce 备份文件恢复（覆盖当前设置与内部列表）';
  String backupExportedToast(NwceBackupReportDto report) => isEn
      ? 'Exported .nwce (${report.settingsCount} prefs, ${report.favoritesCount} likes, ${report.playlistsCount} lists)'
      : '已导出 .nwce 备份（${report.settingsCount} 项设置 · ${report.favoritesCount} 首喜欢 · ${report.playlistsCount} 个列表）';
  String backupImportedToast(NwceBackupReportDto report) => isEn
      ? 'Restored .nwce (${report.settingsCount} prefs, ${report.favoritesCount} likes, ${report.playlistsCount} lists)'
      : '已恢复 .nwce 备份（${report.settingsCount} 项设置 · ${report.favoritesCount} 首喜欢 · ${report.playlistsCount} 个列表）';
  String backupFailedToast(String err) =>
      isEn ? 'Backup operation failed: $err' : '备份操作失败：$err';
  String get folderManagerTitle => isEn ? 'Library Folders' : '曲库文件夹管理';
  String get folderManagerSubtitle =>
      isEn ? 'Manage local music folders & scan library' : '管理本地音乐目录与曲库扫描';
  String get languageTitle => isEn ? 'Language / 语言' : '语言 / Language';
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
  String get resetAppSubtitle =>
      isEn ? 'Reset the app to its initial state' : '将软件重置为初始状态';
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
      isEn ? 'Customize UI accent highlight color' : '修改ui的主题高亮颜色';
  String get accentFromCoverTitle =>
      isEn ? 'Auto Accent from Cover' : '根据歌曲封面自动配置';
  String get accentFromCoverSubtitle => isEn
      ? 'Uses your chosen color when default CD artwork is shown'
      : '若为默认封面则使用用户设置的主题色';
  String get fontDisplayTitle => isEn ? 'Font Display' : '字体显示';
  String fontDisplayModeLabel(FontDisplayMode mode) {
    return switch (mode) {
      FontDisplayMode.auto => isEn ? 'Auto' : '自动',
      FontDisplayMode.light => isEn ? 'Light Text' : '浅色',
      FontDisplayMode.dark => isEn ? 'Dark Text' : '深色',
    };
  }
  String get blurIntensityTitle => isEn ? 'Background Blur' : '背景模糊度';
  String blurIntensitySubtitle(double blur) => blur <= 10
      ? (isEn
            ? 'Secondary frosted glass enabled for readability'
            : '已自动启用二级局部毛玻璃保护可读性')
      : (isEn ? 'Adjust fullscreen album cover backdrop blur' : '调节全屏专辑封面氛围模糊强度');
  String get blurClearLabel => isEn ? '0px Sharp' : '0px 清晰';
  String get blurAmbientLabel => isEn ? '50px Ambient' : '50px 氛围';
  String get hapticFeedbackTitle => isEn ? 'Haptic Feedback' : '触感震动';
  String hapticFeedbackSubtitle({
    required bool enabled,
    required int percent,
  }) => enabled
      ? (isEn ? 'Strength $percent%' : '当前震动强度 $percent%')
      : (isEn ? 'Interaction vibration disabled' : '已关闭点击与滑动震动反馈');
  String get hapticLightLabel => isEn ? 'Light' : '轻';
  String get hapticStrongLabel => isEn ? 'Strong' : '强';

  // HSV Color Picker
  String get colorPickerTitle => isEn ? 'Accent Color' : '主题强调色';
  String get coverSwatchesTitle =>
      isEn ? 'Cover Dominant Swatches & Sakura Pink' : '当前封面三分推荐色 & 樱花粉';
  String get defaultSwatchesTitle =>
      isEn ? 'Recommended Swatches (Sakura Pink)' : '推荐色板（樱花粉）';
  String get resetDefaultColor => isEn ? 'Reset Default' : '恢复默认';
  String get applyAccentColor => isEn ? 'Apply Color' : '应用主题色';

  // Audio Output Interface (AAudio default on Android 8+ / OpenSL ES on Android 7)
  String get backendFallbackTitle => isEn ? 'Audio Output Interface' : '音频输出接口';
  String get backendFallbackHint => isEn
      ? 'AAudio low-latency output is used by default. Switch to OpenSL ES if your device encounters compatibility issues.'
      : '默认使用 AAudio 低延迟输出通道，如遇部分机型兼容性问题可切换为 OpenSL ES。';
  String get aAudioUnsupportedAndroid7Desc =>
      isEn ? 'Requires Android 8.0 or above' : '仅支持 Android 8.0 及以上';
  String backendFallbackHintForDevice({required bool supportsAAudio}) {
    if (!supportsAAudio) {
      return isEn
          ? 'AAudio requires Android 8.0 or above. OpenSL ES is automatically enabled on this device.'
          : 'AAudio 仅支持 Android 8.0 及以上系统，当前设备已自动启用 OpenSL ES 原生音频输出。';
    }
    return backendFallbackHint;
  }
  String backendOptionDesc(AudioBackendPreferenceDto opt) {
    return switch (opt) {
      AudioBackendPreferenceDto.openSlEs =>
        isEn ? 'Classic high-compatibility native output' : '经典高兼容性原生音频输出',
      _ => isEn ? 'Recommended · Low-latency native output' : '默认推荐 · 低延迟原生音频输出',
    };
  }
  String backendSwitchedToast(AudioBackendPreferenceDto opt) => isEn
      ? 'Audio output switched to ${backendOptionLabel(opt)}'
      : '音频输出接口已切换为 ${backendOptionLabel(opt)}';
  String backendOptionLabel(AudioBackendPreferenceDto opt) {
    return switch (opt) {
      AudioBackendPreferenceDto.openSlEs => 'OpenSL ES',
      _ => 'AAudio',
    };
  }

  // 4-Step Welcome Onboarding
  String get onboardingWelcomeBtn => isEn ? 'Welcome' : '欢迎';
  String get onboardingTagline =>
      isEn ? 'Just an ordinary music player' : '一个普普通通的播放器';
  String get onboardingStepPermTitle =>
      isEn ? 'Storage & Music Library' : '储存权限与音乐目录';
  String get onboardingStepPermSubtitle => isEn
      ? 'Grant local storage access and pick your music folders, or set them up later in Settings.'
      : '授予本地储存权限并选择音乐目录，也可以稍后再在设置中添加。';
  String get onboardingPermGranted => isEn ? 'Storage Access Granted' : '储存权限已授予';
  String get onboardingPermNeeded => isEn ? 'Storage Permission Required' : '尚未授予储存权限';
  String get onboardingGrantPermBtn => isEn ? 'Grant Permission' : '获取储存权限';
  String get onboardingAddFolderBtn => isEn ? 'Choose Music Folder' : '选择音乐路径';
  String get onboardingChooseLater => isEn ? 'Choose Later' : '稍后选择';
  String get onboardingNextStep => isEn ? 'Next' : '下一步';
  String get onboardingPrevStep => isEn ? 'Back' : '上一步';
  String get onboardingStepAudioThemeTitle =>
      isEn ? 'Audio & Theme Color' : '输出接口与主题色';
  String get onboardingStepAudioThemeSubtitle => isEn
      ? 'Choose your preferred audio output interface and personal accent color.'
      : '选择音频输出接口，并挑一个属于你的主题强调色。';
  String get onboardingEncoderSection => isEn ? 'Audio Output Interface' : '选择音频输出接口';
  String get onboardingThemeSection => isEn ? 'Theme Accent Color' : '选择主题色';
  String get onboardingCustomHue => isEn ? 'Custom Hue' : '自定义色相';
  String get onboardingReadyTitle => isEn ? 'Welcome to WindChime' : '欢迎使用';
  String get onboardingReadySubtitle => isEn
      ? 'Everything is ready. Enjoy pure lossless music.'
      : '一切准备就绪，开始你的纯净听歌之旅吧。';
  String get onboardingStartBtn => isEn ? 'Start Listening' : '开始使用';
  String onboardingFoldersSummary(int count) => count > 0
      ? (isEn ? '$count folder(s) added' : '已添加 $count 个音乐目录')
      : (isEn ? 'Folders can be added anytime' : '稍后在设置中添加曲库');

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

  // Phase 3: Agile ambient flow toggle & shared custom color dialog
  String get agilePauseAmbientTitle =>
      isEn ? 'Pause Background Flow' : '暂停时停止背景流动';
  String get agilePauseAmbientSubtitle => isEn
      ? 'Freeze flowing cover colors when paused'
      : '播放暂停或停止时冻结流动背景光效';
  String get customColorBtn => isEn ? 'Custom' : '自定义';
  String get resetSakuraBtn => isEn ? 'Sakura Default' : '恢复樱花粉';
  String get applyColorBtn => isEn ? 'Apply' : '应用';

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

  // Lyrics transition speed & stagger settings
  String get lyricsAnimSectionTitle =>
      isEn ? 'Lyrics Switch Motion' : '歌词切歌动效';
  String get lyricsAnimSpeedTitle =>
      isEn ? 'Transition Speed' : '切换动画速度';
  String get lyricsAnimSpeedSubtitle => isEn
      ? 'Adjust overall speed of lyrics slide-out & slide-in'
      : '调节切歌时歌词滑出与滑入的整体快慢';
  String get lyricsLineStaggerTitle =>
      isEn ? 'Line-by-Line Stagger' : '逐行错落间隔';
  String get lyricsLineStaggerSubtitle => isEn
      ? 'Cascade delay between rows (0ms moves together)'
      : '调节相邻歌词行的逐级延迟（0ms 为整体同步滑动）';
  String get lyricsSpeedSlow => isEn ? 'Slow' : '柔和';
  String get lyricsSpeedFast => isEn ? 'Fast' : '疾速';
  String get lyricsStaggerSync => isEn ? 'Sync' : '同步';
  String get lyricsStaggerFlow => isEn ? 'Flow' : '流瀑';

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
