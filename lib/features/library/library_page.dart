import 'dart:async';
import 'dart:ui';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge.dart' show Int64List;
import 'package:material_ui/material_ui.dart';
import 'package:windchime/app/shell/navigation_state.dart';
import 'package:windchime/app/state/windchime_state.dart';
import 'package:windchime/app/theme/windchime_glass_theme.dart';
import 'package:windchime/app/theme/windchime_motion.dart';
import 'package:windchime/app/widgets/ambient_cover_backdrop.dart';
import 'package:windchime/app/widgets/feather_mask.dart';
import 'package:windchime/app/widgets/glass_container.dart';
import 'package:windchime/app/widgets/marquee_text.dart';
import 'package:windchime/app/widgets/tactile_glass_button.dart';
import 'package:windchime/app/widgets/windchime_icons.dart';
import 'package:windchime/src/rust/api/commands/library.dart' as rust_lib;
import 'package:windchime/src/rust/api/commands/playback.dart' as rust_pb;
import 'package:windchime/src/rust/api/dto.dart';

/// Page 2: Local Music Library (11 dimensions including Hi-Res & DSD, true
/// `SliverFixedExtentList` virtualization, D7 minimal LIKE search, clickable folder
/// breadcrumbs with `.m3u` support, and audiophile 3-line right-aligned specs).
class WindChimeLibraryPage extends ConsumerStatefulWidget {
  const WindChimeLibraryPage({super.key});

  @override
  ConsumerState<WindChimeLibraryPage> createState() =>
      _WindChimeLibraryPageState();
}

class _WindChimeLibraryPageState extends ConsumerState<WindChimeLibraryPage> {
  static const double _trackRowExtent = 70.0;
  static const double _groupRowExtent = 66.0;
  static const int _pageSize = 200;

  final TextEditingController _searchController = TextEditingController();
  Timer? _searchDebounce;

  bool _loading = false;
  String? _error;

  List<TrackSummaryDto> _tracks = const [];
  int _totalTrackCount = 0;
  bool _hasMoreTracks = false;

  List<GroupSummaryDto> _groups = const [];
  FolderListingDto? _folderListing;

  String _lastLoadKey = '';
  bool _detailMenuOpen = false;

  @override
  void dispose() {
    _searchDebounce?.cancel();
    _searchController.dispose();
    super.dispose();
  }

  String _computeLoadKey(
    ShellNavigationState nav,
    LibrarySyncState sync,
    bool engineReady,
  ) {
    final drill = nav.libraryDrillDown;
    return [
      engineReady,
      nav.activeLibraryTab.key,
      nav.librarySearchOpen,
      nav.librarySearchQuery.trim(),
      drill?.groupId ?? '',
      drill?.folderStack.join('|') ?? '',
      sync.tracksRevision,
      sync.favoritesRevision,
      sync.playlistsRevision,
      sync.rootsRevision,
    ].join('::');
  }

  Future<void> _loadCurrentView({bool append = false}) async {
    final bootstrap = ref.read(engineBootstrapProvider);
    if (!bootstrap.ready) return;

    final nav = ref.read(shellNavigationProvider);
    if (!append) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }

    try {
      // 1. D7 Minimal Search mode (single-field LIKE across title / artist / album)
      if (nav.librarySearchOpen && nav.librarySearchQuery.trim().isNotEmpty) {
        final offset = append ? _tracks.length : 0;
        final page = await rust_lib.searchTracks(
          query: nav.librarySearchQuery.trim(),
          page: PageRequestDto(offset: offset, limit: _pageSize),
        );
        if (!mounted) return;
        setState(() {
          _tracks = append ? [..._tracks, ...page.items] : page.items;
          _totalTrackCount = page.totalCount;
          _hasMoreTracks = page.hasMore;
          _groups = const [];
          _folderListing = null;
          _loading = false;
        });
        return;
      }

      final tab = nav.activeLibraryTab;
      final drill = nav.libraryDrillDown;

      // 2. Folder browser mode with breadcrumbs & `.m3u` listings
      if (tab == LibraryTabId.folders) {
        final currentDir = (drill != null && drill.folderStack.isNotEmpty)
            ? drill.folderStack.last
            : null;
        final listing = await rust_lib.listFolderEntries(dirPath: currentDir);
        if (!mounted) return;
        setState(() {
          _folderListing = listing;
          _tracks = listing.tracks;
          _totalTrackCount = listing.tracks.length;
          _hasMoreTracks = false;
          _groups = const [];
          _loading = false;
        });
        return;
      }

      // 3. First-level group tabs (Artist / Album / AlbumArtist / Genre / Playlist)
      final groupKind = _groupKindForTab(tab);
      if (groupKind != null && drill == null) {
        final page = await rust_lib.queryGroups(
          kind: groupKind,
          page: const PageRequestDto(offset: 0, limit: 500),
        );
        if (!mounted) return;
        setState(() {
          _groups = page.items;
          _tracks = const [];
          _folderListing = null;
          _totalTrackCount = page.totalCount;
          _hasMoreTracks = false;
          _loading = false;
        });
        return;
      }

      // 4. Flat or drilled-down track list
      final filter = _trackFilterFor(tab, drill);
      final offset = append ? _tracks.length : 0;
      final page = await rust_lib.queryTracks(
        filter: filter,
        page: PageRequestDto(offset: offset, limit: _pageSize),
      );
      if (!mounted) return;
      setState(() {
        _tracks = append ? [..._tracks, ...page.items] : page.items;
        _totalTrackCount = page.totalCount;
        _hasMoreTracks = page.hasMore;
        _groups = const [];
        _folderListing = null;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.toString();
        _loading = false;
      });
    }
  }

  GroupKindDto? _groupKindForTab(LibraryTabId tab) {
    return switch (tab) {
      LibraryTabId.artists => GroupKindDto.artist,
      LibraryTabId.albums => GroupKindDto.album,
      LibraryTabId.albumArtists => GroupKindDto.albumArtist,
      LibraryTabId.genres => GroupKindDto.genre,
      LibraryTabId.playlists => GroupKindDto.playlist,
      _ => null,
    };
  }

  TrackFilterDto _trackFilterFor(LibraryTabId tab, LibraryDrillDown? drill) {
    if (drill != null && drill.groupId != null) {
      return switch (drill.tab) {
        LibraryTabId.artists => TrackFilterDto.byArtist(
          artistId: int.tryParse(drill.groupId!) ?? 0,
        ),
        LibraryTabId.albums => TrackFilterDto.byAlbum(
          albumName: drill.groupId!,
        ),
        LibraryTabId.albumArtists => TrackFilterDto.byAlbumArtist(
          albumArtist: drill.groupId!,
        ),
        LibraryTabId.genres => TrackFilterDto.byGenre(genre: drill.groupId!),
        LibraryTabId.playlists => TrackFilterDto.byPlaylist(
          playlistId: int.tryParse(drill.groupId!) ?? 0,
        ),
        _ => const TrackFilterDto.all(),
      };
    }
    return switch (tab) {
      LibraryTabId.favorites => const TrackFilterDto.favorites(),
      LibraryTabId.hiRes => const TrackFilterDto.hiRes(),
      LibraryTabId.dsd => const TrackFilterDto.dsd(),
      LibraryTabId.externalTracks => const TrackFilterDto.external_(),
      _ => const TrackFilterDto.all(),
    };
  }

  Future<void> _playFromList(List<TrackSummaryDto> list, int index) async {
    if (list.isEmpty) return;
    HapticFeedback.selectionClick();
    final ids = Int64List.fromList(list.map((t) => t.id).toList());
    await rust_pb.setQueueAndPlay(trackIds: ids, startIndex: index);
  }

  @override
  Widget build(BuildContext context) {
    final nav = ref.watch(shellNavigationProvider);
    final prefs = ref.watch(uiPrefsProvider);
    final sync = ref.watch(librarySyncProvider);
    final bootstrap = ref.watch(engineBootstrapProvider);
    final activeTrackId = ref.watch(playbackProvider.select((s) => s.track?.id));
    final glass = WindChimeGlassTheme.of(context);

    final nextKey = _computeLoadKey(nav, sync, bootstrap.ready);
    if (bootstrap.ready && nextKey != _lastLoadKey) {
      _lastLoadKey = nextKey;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) unawaited(_loadCurrentView());
      });
    }

    final media = MediaQuery.of(context);
    final contentWidth = (media.size.width * 0.90).clamp(280.0, 520.0);
    final visibleTabs = prefs.visibleTabs;

    return Stack(
      fit: StackFit.expand,
      children: [
        Padding(
          padding: EdgeInsets.only(top: media.padding.top + 14),
          child: Center(
            child: SizedBox(
              width: contentWidth,
              child: Column(
                children: [
                  // Header Row matching `files/index.html` (`ref_p2.png`): `文件浏览` + Search + 4-Dot Morph Menu
                  Row(
                    children: [
                      Text(
                        '文件浏览',
                        style: TextStyle(
                          fontSize: 24,
                          fontWeight: FontWeight.w700,
                          color: glass.foregroundStrongColor,
                        ),
                      ),
                      const Spacer(),
                      // D7 Search Toggle Button
                      WindChimeTactileButton(
                        useGlassContainer: true,
                        forceBackdropBlur: true,
                        width: 44,
                        height: 44,
                        borderRadius: BorderRadius.circular(22),
                        isActive: nav.librarySearchOpen,
                        semanticLabel: '搜索歌曲',
                        onTap: () {
                          final nextOpen = !nav.librarySearchOpen;
                          if (!nextOpen) _searchController.clear();
                          ref
                              .read(shellNavigationProvider.notifier)
                              .setLibrarySearchOpen(nextOpen);
                        },
                        builder: (_, fg, _) => WindChimeIcon(
                          nav.librarySearchOpen
                              ? WindChimeIconData.close
                              : WindChimeIconData.search,
                          size: 20,
                          color: fg,
                        ),
                      ),
                      const SizedBox(width: 8),
                      // Right-top 4-dot Morph Menu Button (`#files_detail`, `ref_p2.png`)
                      WindChimeTactileButton(
                        useGlassContainer: true,
                        forceBackdropBlur: true,
                        width: 48,
                        height: 48,
                        borderRadius: BorderRadius.circular(24),
                        semanticLabel: '分类栏设置',
                        onTap: () => setState(() => _detailMenuOpen = true),
                        builder: (_, fg, _) => WindChimeIcon(
                          WindChimeIconData.fourDots,
                          size: 24,
                          color: fg,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 14),

                  // Full-width Horizontal Bouncing Category Bar (`choice_bar.css`: 50px height, horizontal30 feather)
                  WindChimeGlassContainer(
                    forceBackdropBlur: true,
                    backdropSigma: 10,
                    height: 50,
                    borderRadius: BorderRadius.circular(25),
                    child: WindChimeFeatherMask(
                      preset: WindChimeFeatherPreset.horizontal30,
                      child: ListView.separated(
                        scrollDirection: Axis.horizontal,
                        physics: const BouncingScrollPhysics(),
                        padding: const EdgeInsets.symmetric(horizontal: 15),
                        itemCount: visibleTabs.length,
                        separatorBuilder: (_, _) => Center(
                          child: Container(
                            width: 2,
                            height: 20,
                            margin: const EdgeInsets.symmetric(horizontal: 3),
                            decoration: BoxDecoration(
                              color: glass.dividerColor,
                              borderRadius: BorderRadius.circular(1),
                            ),
                          ),
                        ),
                        itemBuilder: (context, index) {
                          final tab = visibleTabs[index];
                          final selected =
                              !nav.librarySearchOpen &&
                              nav.activeLibraryTab == tab;
                          return Center(
                            child: GestureDetector(
                              behavior: HitTestBehavior.opaque,
                              onTap: () {
                                HapticFeedback.selectionClick();
                                if (nav.librarySearchOpen) {
                                  ref
                                      .read(shellNavigationProvider.notifier)
                                      .setLibrarySearchOpen(false);
                                  _searchController.clear();
                                }
                                ref
                                    .read(shellNavigationProvider.notifier)
                                    .selectLibraryTab(tab);
                              },
                              child: AnimatedContainer(
                                duration: const Duration(milliseconds: 200),
                                curve: Curves.ease,
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 15,
                                  vertical: 8,
                                ),
                                decoration: BoxDecoration(
                                  borderRadius: BorderRadius.circular(20),
                                  color: selected
                                      ? glass.activeChipSurfaceColor
                                      : Colors.transparent,
                                ),
                                child: Text(
                                  tab.label,
                                  style: TextStyle(
                                    fontSize: 14,
                                    fontWeight: FontWeight.w600,
                                    color: selected
                                        ? glass.accentColor
                                        : glass.foregroundStrongColor,
                                  ),
                                ),
                              ),
                            ),
                          );
                        },
                      ),
                    ),
                  ),

              // D7 Minimal Search Input Capsule
              if (nav.librarySearchOpen) ...[
                const SizedBox(height: 8),
                WindChimeGlassContainer(
                  forceBackdropBlur: true,
                  backdropSigma: 12,
                  height: 44,
                  borderRadius: BorderRadius.circular(22),
                  padding: const EdgeInsets.symmetric(horizontal: 14),
                  child: Row(
                    children: [
                      Icon(
                        Icons.search_rounded,
                        size: 18,
                        color: glass.foregroundMutedColor,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: TextField(
                          controller: _searchController,
                          autofocus: true,
                          style: TextStyle(
                            fontSize: 14,
                            color: glass.foregroundStrongColor,
                          ),
                          decoration: InputDecoration(
                            isDense: true,
                            border: InputBorder.none,
                            hintText: '搜索标题、歌手或专辑...',
                            hintStyle: TextStyle(
                              fontSize: 13.5,
                              color: glass.foregroundMutedColor,
                            ),
                          ),
                          onChanged: (value) {
                            _searchDebounce?.cancel();
                            _searchDebounce = Timer(
                              const Duration(milliseconds: 160),
                              () {
                                if (!mounted) return;
                                ref
                                    .read(shellNavigationProvider.notifier)
                                    .setLibrarySearchQuery(value);
                              },
                            );
                          },
                        ),
                      ),
                      if (_searchController.text.isNotEmpty)
                        GestureDetector(
                          onTap: () {
                            _searchController.clear();
                            ref
                                .read(shellNavigationProvider.notifier)
                                .setLibrarySearchQuery('');
                          },
                          child: Icon(
                            Icons.clear_rounded,
                            size: 18,
                            color: glass.foregroundMutedColor,
                          ),
                        ),
                    ],
                  ),
                ),
              ],

              // Breadcrumb bar for group drill-down or folder navigation
              if (!nav.librarySearchOpen &&
                  (nav.libraryDrillDown != null ||
                      nav.activeLibraryTab == LibraryTabId.folders)) ...[
                const SizedBox(height: 8),
                _buildBreadcrumbBar(nav, glass),
              ],

              // Scan progress banner while Rust background scanner runs
              if (sync.scanning) ...[
                const SizedBox(height: 8),
                WindChimeGlassContainer(
                  height: 36,
                  borderRadius: BorderRadius.circular(18),
                  padding: const EdgeInsets.symmetric(horizontal: 14),
                  child: Row(
                    children: [
                      SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: glass.accentColor,
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          '扫描中 ${sync.scanned}/${sync.total > 0 ? sync.total : "?"}  ${sync.currentFile}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 11.5,
                            color: glass.foregroundColor,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],

              const SizedBox(height: 14),

              // Main Liquid Glass Panel (`files_main_bar.css`, `ref_p2.png`) with slide-up tab switch!
              Expanded(
                child: Padding(
                  padding: EdgeInsets.only(bottom: media.padding.bottom + 140),
                  child: WindChimeGlassContainer(
                    borderRadius: BorderRadius.circular(25),
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                    child: AnimatedSwitcher(
                      duration: WindChimeMotion.standard,
                      switchInCurve: WindChimeMotion.snappyPress,
                      switchOutCurve: Curves.easeOut,
                      transitionBuilder: (child, anim) => SlideTransition(
                        position: Tween<Offset>(
                          begin: const Offset(0, 0.14),
                          end: Offset.zero,
                        ).animate(anim),
                        child: FadeTransition(opacity: anim, child: child),
                      ),
                      child: KeyedSubtree(
                        key: ValueKey<String>(
                          '${nav.activeLibraryTab.key}_${nav.librarySearchOpen}_${nav.libraryDrillDown?.groupId ?? ""}',
                        ),
                        child: _buildMainContent(
                          nav: nav,
                          glass: glass,
                          bottomPad: 20,
                          activeTrackId: activeTrackId,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    ),

    // Morphing Detail Menu Overlay (`#files_detail.active`, `ref_lib_menu.png`)
    if (_detailMenuOpen)
      Positioned.fill(
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => setState(() => _detailMenuOpen = false),
          child: BackdropFilter(
            filter: ImageFilter.blur(sigmaX: 14, sigmaY: 14),
            child: Container(
              color: Colors.transparent,
              alignment: const Alignment(0, -0.22),
              child: GestureDetector(
                onTap: () {},
                child: TweenAnimationBuilder<double>(
                  tween: Tween<double>(begin: 0.72, end: 1.0),
                  duration: WindChimeMotion.standard,
                  curve: WindChimeMotion.jelly,
                  builder: (_, scale, child) =>
                      Transform.scale(scale: scale, child: child),
                  child: WindChimeGlassContainer(
                    width: contentWidth * 0.72,
                    borderRadius: BorderRadius.circular(22),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 20,
                      vertical: 22,
                    ),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                      children: [
                        _buildDetailMenuOption(
                          glass: glass,
                          icon: WindChimeIconData.listOptions,
                          label: '列表选项',
                          onTap: () {
                            setState(() => _detailMenuOpen = false);
                            ref
                                .read(shellNavigationProvider.notifier)
                                .openModal(ActiveModalKind.tabEditor);
                          },
                        ),
                        _buildDetailMenuOption(
                          glass: glass,
                          icon: WindChimeIconData.plus,
                          label: '音乐目录',
                          onTap: () {
                            setState(() => _detailMenuOpen = false);
                            final navNotifier = ref.read(
                              shellNavigationProvider.notifier,
                            );
                            navNotifier.setPage(ShellPageIndex.settings);
                            navNotifier.openSettingsSubPage(
                              SettingsSubPage.folderManager,
                            );
                          },
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
  ],
);
  }

  Widget _buildDetailMenuOption({
    required WindChimeGlassTheme glass,
    required WindChimeIconData icon,
    required String label,
    required VoidCallback onTap,
  }) {
    return WindChimeTactileButton(
      pressedScale: WindChimeMotion.scaleButtonPress,
      onTap: onTap,
      builder: (_, fg, _) => Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          WindChimeGlassContainer(
            width: 46,
            height: 46,
            borderRadius: BorderRadius.circular(23),
            alignment: Alignment.center,
            child: WindChimeIcon(icon, size: 22, color: fg),
          ),
          const SizedBox(height: 6),
          Text(
            label,
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w600,
              color: glass.foregroundColor,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildBreadcrumbBar(
    ShellNavigationState nav,
    WindChimeGlassTheme glass,
  ) {
    final drill = nav.libraryDrillDown;
    if (nav.activeLibraryTab == LibraryTabId.folders) {
      final stack = drill?.folderStack ?? const <String>[];
      return WindChimeGlassContainer(
        height: 36,
        borderRadius: BorderRadius.circular(18),
        padding: const EdgeInsets.symmetric(horizontal: 12),
        child: ListView(
          scrollDirection: Axis.horizontal,
          children: [
            _crumbChip(
              label: '音乐根目录',
              active: stack.isEmpty,
              glass: glass,
              onTap: () => ref
                  .read(shellNavigationProvider.notifier)
                  .jumpFolderBreadcrumb(-1),
            ),
            for (var i = 0; i < stack.length; i++) ...[
              Center(
                child: Icon(
                  Icons.chevron_right_rounded,
                  size: 16,
                  color: glass.foregroundMutedColor,
                ),
              ),
              _crumbChip(
                label: stack[i]
                        .split(RegExp(r'[/\\]'))
                        .where((s) => s.isNotEmpty)
                        .lastOrNull ??
                    stack[i],
                active: i == stack.length - 1,
                glass: glass,
                onTap: () => ref
                    .read(shellNavigationProvider.notifier)
                    .jumpFolderBreadcrumb(i),
              ),
            ],
          ],
        ),
      );
    }

    if (drill == null) return const SizedBox.shrink();
    return WindChimeGlassContainer(
      height: 38,
      borderRadius: BorderRadius.circular(19),
      padding: const EdgeInsets.symmetric(horizontal: 12),
      child: Row(
        children: [
          GestureDetector(
            onTap: () => ref.read(shellNavigationProvider.notifier).consumeBack(),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  Icons.arrow_back_ios_new_rounded,
                  size: 14,
                  color: glass.readableAccentColor,
                ),
                const SizedBox(width: 4),
                Text(
                  drill.tab.label,
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                    color: glass.readableAccentColor,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              drill.title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w700,
                color: glass.foregroundStrongColor,
              ),
            ),
          ),
          Text(
            '$_totalTrackCount 首',
            style: TextStyle(fontSize: 11.5, color: glass.foregroundMutedColor),
          ),
        ],
      ),
    );
  }

  Widget _crumbChip({
    required String label,
    required bool active,
    required WindChimeGlassTheme glass,
    required VoidCallback onTap,
  }) {
    return GestureDetector(
      onTap: onTap,
      child: Center(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 4),
          child: Text(
            label,
            style: TextStyle(
              fontSize: 12.5,
              fontWeight: active ? FontWeight.w700 : FontWeight.w500,
              color: active ? glass.readableAccentColor : glass.foregroundColor,
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildMainContent({
    required ShellNavigationState nav,
    required WindChimeGlassTheme glass,
    required double bottomPad,
    required int? activeTrackId,
  }) {
    if (_loading) {
      return Center(child: CircularProgressIndicator(color: glass.accentColor));
    }
    if (_error != null) {
      return Center(
        child: Text(
          '曲库加载失败：$_error',
          textAlign: TextAlign.center,
          style: TextStyle(color: glass.foregroundColor),
        ),
      );
    }

    // Folder View (subfolders + `.m3u` playlists + direct tracks)
    if (!nav.librarySearchOpen &&
        nav.activeLibraryTab == LibraryTabId.folders &&
        _folderListing != null) {
      final listing = _folderListing!;
      final empty =
          listing.folders.isEmpty &&
          listing.playlists.isEmpty &&
          listing.tracks.isEmpty;
      if (empty) {
        return _buildEmptyLibraryPrompt(glass);
      }
      return WindChimeFeatherMask(
        preset: WindChimeFeatherPreset.vertical25,
        child: CustomScrollView(
          physics: const BouncingScrollPhysics(
            parent: AlwaysScrollableScrollPhysics(),
          ),
          slivers: [
            if (listing.folders.isNotEmpty)
              SliverFixedExtentList.builder(
                itemExtent: _groupRowExtent,
                itemCount: listing.folders.length,
                itemBuilder: (context, index) {
                  final f = listing.folders[index];
                  return _buildFolderRow(f, glass);
                },
              ),
            if (listing.playlists.isNotEmpty)
              SliverFixedExtentList.builder(
                itemExtent: _groupRowExtent,
                itemCount: listing.playlists.length,
                itemBuilder: (context, index) {
                  final pl = listing.playlists[index];
                  return _buildFolderPlaylistRow(pl, glass);
                },
              ),
            if (listing.tracks.isNotEmpty)
              SliverFixedExtentList.builder(
                itemExtent: _trackRowExtent,
                itemCount: listing.tracks.length,
                itemBuilder: (context, index) {
                  final track = listing.tracks[index];
                  return _LibraryTrackRow(
                    track: track,
                    isActive: activeTrackId == track.id,
                    onTapPlay: () => unawaited(_playFromList(listing.tracks, index)),
                    onTapDetail: () => ref
                        .read(shellNavigationProvider.notifier)
                        .openTrackDetail(track.id),
                  );
                },
              ),
            SliverPadding(padding: EdgeInsets.only(bottom: bottomPad)),
          ],
        ),
      );
    }

    // Group View (Artist / Album / AlbumArtist / Genre / Playlist)
    if (_groups.isNotEmpty) {
      return WindChimeFeatherMask(
        preset: WindChimeFeatherPreset.vertical25,
        child: CustomScrollView(
          physics: const BouncingScrollPhysics(
            parent: AlwaysScrollableScrollPhysics(),
          ),
          slivers: [
            SliverPadding(
              padding: EdgeInsets.only(top: 4, bottom: bottomPad),
              sliver: SliverFixedExtentList.builder(
                itemExtent: _groupRowExtent,
                itemCount: _groups.length,
                itemBuilder: (context, index) {
                  final g = _groups[index];
                  return _buildGroupRow(g, nav.activeLibraryTab, glass);
                },
              ),
            ),
          ],
        ),
      );
    }

    // Empty State
    if (_tracks.isEmpty) {
      if (nav.librarySearchOpen) {
        return Center(
          child: Text(
            nav.librarySearchQuery.trim().isEmpty
                ? '输入关键词查找曲库中的歌曲'
                : '没有找到与「${nav.librarySearchQuery.trim()}」匹配的歌曲',
            style: TextStyle(fontSize: 13.5, color: glass.foregroundMutedColor),
          ),
        );
      }
      return _buildEmptyLibraryPrompt(glass);
    }

    // True O(1) Virtualized Track List (`SliverFixedExtentList`)
    return WindChimeFeatherMask(
      preset: WindChimeFeatherPreset.vertical25,
      child: NotificationListener<ScrollNotification>(
        onNotification: (notif) {
          if (_hasMoreTracks &&
              !_loading &&
              notif.metrics.pixels >= notif.metrics.maxScrollExtent - 320) {
            unawaited(_loadCurrentView(append: true));
          }
          return false;
        },
        child: CustomScrollView(
          key: PageStorageKey<String>(
            'tracks_${nav.activeLibraryTab.key}_${nav.libraryDrillDown?.groupId ?? "root"}',
          ),
          physics: const BouncingScrollPhysics(
            parent: AlwaysScrollableScrollPhysics(),
          ),
          slivers: [
            SliverPadding(
              padding: EdgeInsets.only(top: 4, bottom: bottomPad),
              sliver: SliverFixedExtentList.builder(
                itemExtent: _trackRowExtent,
                itemCount: _tracks.length,
                itemBuilder: (context, index) {
                  final track = _tracks[index];
                  return _LibraryTrackRow(
                    track: track,
                    isActive: activeTrackId == track.id,
                    onTapPlay: () => unawaited(_playFromList(_tracks, index)),
                    onTapDetail: () => ref
                        .read(shellNavigationProvider.notifier)
                        .openTrackDetail(track.id),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildEmptyLibraryPrompt(WindChimeGlassTheme glass) {
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            Icons.library_music_outlined,
            size: 46,
            color: glass.foregroundMutedColor,
          ),
          const SizedBox(height: 12),
          Text(
            '这里还没有音乐哦',
            style: TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.w600,
              color: glass.foregroundStrongColor,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            '去设置页添加本地音乐文件夹并扫描即可聆听',
            style: TextStyle(fontSize: 12.5, color: glass.foregroundMutedColor),
          ),
          const SizedBox(height: 16),
          WindChimeTactileButton(
            useGlassContainer: true,
            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 10),
            borderRadius: BorderRadius.circular(22),
            onTap: () {
              ref
                  .read(shellNavigationProvider.notifier)
                  .setPage(ShellPageIndex.settings);
              ref
                  .read(shellNavigationProvider.notifier)
                  .openSettingsSubPage(SettingsSubPage.folderManager);
            },
            builder: (_, _, _) => Text(
              '前往添加音乐文件夹',
              style: TextStyle(
                fontSize: 13.5,
                fontWeight: FontWeight.w700,
                color: glass.readableAccentColor,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildGroupRow(
    GroupSummaryDto group,
    LibraryTabId tab,
    WindChimeGlassTheme glass,
  ) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: WindChimeTactileButton(
        useGlassContainer: true,
        pressedScale: WindChimeMotion.scaleContainerPress,
        borderRadius: BorderRadius.circular(22),
        padding: const EdgeInsets.symmetric(horizontal: 10),
        onTap: () => ref
            .read(shellNavigationProvider.notifier)
            .pushLibraryGroup(tab, group.id, group.title),
        builder: (_, _, _) => Row(
          children: [
            WindChimeCoverImage(
              coverPath: group.thumbCoverPath,
              size: 42,
              borderRadius: BorderRadius.circular(11),
              cacheDimension: 96,
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    group.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w700,
                      color: glass.foregroundStrongColor,
                    ),
                  ),
                  if (group.subtitle != null && group.subtitle!.isNotEmpty)
                    Text(
                      group.subtitle!,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 11.5,
                        color: glass.foregroundMutedColor,
                      ),
                    ),
                ],
              ),
            ),
            Text(
              '${group.trackCount} 首',
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: glass.foregroundMutedColor,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
            const SizedBox(width: 4),
            Icon(
              Icons.chevron_right_rounded,
              size: 18,
              color: glass.foregroundMutedColor,
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildFolderRow(FolderEntryDto folder, WindChimeGlassTheme glass) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: WindChimeTactileButton(
        useGlassContainer: true,
        pressedScale: WindChimeMotion.scaleContainerPress,
        borderRadius: BorderRadius.circular(22),
        padding: const EdgeInsets.symmetric(horizontal: 14),
        onTap: () => ref
            .read(shellNavigationProvider.notifier)
            .pushFolderPath(folder.path, folder.name),
        builder: (_, _, _) => Row(
          children: [
            Icon(Icons.folder_rounded, size: 26, color: glass.accentColor),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                folder.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w700,
                  color: glass.foregroundStrongColor,
                ),
              ),
            ),
            Text(
              '${folder.trackCount} 首',
              style: TextStyle(
                fontSize: 12,
                color: glass.foregroundMutedColor,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
            const SizedBox(width: 4),
            Icon(
              Icons.chevron_right_rounded,
              size: 18,
              color: glass.foregroundMutedColor,
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildFolderPlaylistRow(
    FolderPlaylistDto playlist,
    WindChimeGlassTheme glass,
  ) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: WindChimeTactileButton(
        useGlassContainer: true,
        pressedScale: WindChimeMotion.scaleContainerPress,
        borderRadius: BorderRadius.circular(22),
        padding: const EdgeInsets.symmetric(horizontal: 14),
        onTap: () => ref
            .read(shellNavigationProvider.notifier)
            .pushLibraryGroup(
              LibraryTabId.playlists,
              playlist.playlistId.toString(),
              playlist.name,
            ),
        builder: (_, _, _) => Row(
          children: [
            Icon(
              Icons.playlist_play_rounded,
              size: 26,
              color: glass.accentColor,
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                '${playlist.name} (.m3u)',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w700,
                  color: glass.foregroundStrongColor,
                ),
              ),
            ),
            Text(
              '${playlist.trackCount} 首',
              style: TextStyle(fontSize: 12, color: glass.foregroundMutedColor),
            ),
          ],
        ),
      ),
    );
  }
}

/// 62px Liquid Glass Track Row with 3-line right-aligned audiophile micro-specs
/// (`96khz / 24bit / 3104kbps`) and isolated 3-dot detail button preventing parent row scale.
class _LibraryTrackRow extends StatefulWidget {
  const _LibraryTrackRow({
    required this.track,
    required this.isActive,
    required this.onTapPlay,
    required this.onTapDetail,
  });

  final TrackSummaryDto track;
  final bool isActive;
  final VoidCallback onTapPlay;
  final VoidCallback onTapDetail;

  @override
  State<_LibraryTrackRow> createState() => _LibraryTrackRowState();
}

class _LibraryTrackRowState extends State<_LibraryTrackRow> {
  bool _rowPressed = false;

  @override
  Widget build(BuildContext context) {
    final glass = WindChimeGlassTheme.of(context);
    final specs = formatAudioSpecLines(
      sampleRateHz: widget.track.sampleRateHz,
      bitDepth: widget.track.bitDepth,
      bitrateBps: widget.track.bitrateBps,
      badge: widget.track.qualityBadge,
    );
    final isAudiophile = widget.track.qualityBadge != QualityBadgeDto.standard;

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: AnimatedScale(
        scale: _rowPressed ? WindChimeMotion.scaleContainerPress : 1.0,
        duration: WindChimeMotion.fast,
        curve: WindChimeMotion.snappyPress,
        child: WindChimeGlassContainer(
          height: 62,
          borderRadius: BorderRadius.circular(25),
          child: Row(
            children: [
              // Main play hit area (isolated from right 3-dot button -> `.no_active`!)
              Expanded(
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTapDown: (_) => setState(() => _rowPressed = true),
                  onTapUp: (_) => setState(() => _rowPressed = false),
                  onTapCancel: () => setState(() => _rowPressed = false),
                  onTap: widget.onTapPlay,
                  child: Padding(
                    padding: const EdgeInsets.only(left: 8, right: 4),
                    child: Row(
                      children: [
                        Container(
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(11),
                            boxShadow: WindChimeGlassTheme.coverThumbShadows,
                          ),
                          child: WindChimeCoverImage(
                            coverPath: widget.track.thumbCoverPath,
                            size: 44,
                            borderRadius: BorderRadius.circular(11),
                            cacheDimension: 96,
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Column(
                            mainAxisAlignment: MainAxisAlignment.center,
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              WindChimeMarqueeText(
                                text: widget.track.title,
                                style: TextStyle(
                                  fontSize: 13.5,
                                  fontWeight: FontWeight.w700,
                                  height: 1.15,
                                  color: widget.isActive
                                      ? glass.readableAccentColor
                                      : glass.foregroundStrongColor,
                                ),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                widget.track.artistDisplay,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 11,
                                  color: glass.foregroundMutedColor,
                                ),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(width: 6),
                        // 3-line right-aligned audiophile micro-typography (doc/01 §2.1 & doc/02 §2.3)
                        Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          crossAxisAlignment: CrossAxisAlignment.end,
                          children: [
                            _microSpec(
                              specs.line1,
                              isAudiophile
                                  ? glass.readableAccentColor
                                  : glass.foregroundMutedColor,
                            ),
                            _microSpec(specs.line2, glass.foregroundMutedColor),
                            _microSpec(specs.line3, glass.foregroundMutedColor),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
              ),

              // Isolated 3-dot detail button (does NOT shrink parent row!)
              WindChimeTactileButton(
                width: 40,
                height: 54,
                minTouchSize: 40,
                pressedScale: WindChimeMotion.scaleIconPress,
                semanticLabel: '曲目详情',
                onTap: widget.onTapDetail,
                builder: (_, fg, _) => Icon(
                  Icons.more_vert_rounded,
                  size: 19,
                  color: fg.withValues(alpha: 0.8),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _microSpec(String text, Color color) {
    return Text(
      text,
      style: TextStyle(
        fontSize: 8.8,
        height: 1.18,
        fontWeight: FontWeight.w600,
        color: color,
        fontFeatures: const [FontFeature.tabularFigures()],
      ),
    );
  }
}
