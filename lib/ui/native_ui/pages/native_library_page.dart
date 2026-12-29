import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart'
    show Int64List;
import 'package:material_ui/material_ui.dart';
import 'package:windchime/core/l10n/windchime_l10n.dart';
import 'package:windchime/core/platform/platform_bridge.dart';
import 'package:windchime/core/platform/playlist_exporter.dart';
import 'package:windchime/core/platform/windchime_haptics.dart';
import 'package:windchime/core/state/navigation_state.dart';
import 'package:windchime/core/state/windchime_state.dart';
import 'package:windchime/src/rust/api/commands/library.dart' as rust_lib;
import 'package:windchime/src/rust/api/commands/playback.dart' as rust_pb;
import 'package:windchime/src/rust/api/dto.dart';
import 'package:windchime/ui/fluid_ui/theme/windchime_motion.dart';
import 'package:windchime/ui/native_ui/native_ui_theme.dart';
import 'package:windchime/ui/shared/playlist_cover_collage.dart';

/// Tab 2 (`文件浏览` / Library) for `native_ui` (简约):
///
/// - Pure-black native Android `AppBar` with inline instant search & scan menu.
/// - Lightweight horizontal `ChoiceChip` bar honoring `uiPrefsProvider.visibleTabs`.
/// - Virtualized `ListView.builder` (`itemExtent: 64`) for songs, folders, dual-zone
///   playlists (internal + external), artists, albums, album artists, genres, Hi-Res & DSD.
/// - Clean dark Material dialogs / bottom sheets for Track Detail (5 actions) and
///   Internal Playlist management (Create / Import / Export / Rename / Delete).
class NativeLibraryPage extends ConsumerStatefulWidget {
  const NativeLibraryPage({super.key});

  @override
  ConsumerState<NativeLibraryPage> createState() => _NativeLibraryPageState();
}

class _NativeLibraryPageState extends ConsumerState<NativeLibraryPage>
    with AutomaticKeepAliveClientMixin {
  static const int _pageSize = 200;
  static const double _rowExtent = 64.0;

  final ScrollController _scrollController = ScrollController();
  final TextEditingController _searchCtrl = TextEditingController();
  Timer? _searchDebounce;

  bool _loading = false;
  String? _error;
  String _lastLoadKey = '';
  int _loadEpoch = 0;

  /// Atomic rendered snapshot (prevents empty-state flicker during tab/sub-item switches — Native #6).
  _NativeLibViewSnapshot? _displayed;
  final Map<String, _NativeLibViewSnapshot> _viewCache =
      <String, _NativeLibViewSnapshot>{};

  // Live grouped search state
  bool _searching = false;
  GroupedSearchResultDto? _searchResult;
  int _searchEpoch = 0;

  @override
  bool get wantKeepAlive => true;

  @override
  void dispose() {
    _searchDebounce?.cancel();
    _scrollController.dispose();
    _searchCtrl.dispose();
    super.dispose();
  }

  String _computeLoadKey(
    LibraryTabId tab,
    LibraryDrillDown? drill,
    LibrarySyncState sync,
    bool ready,
  ) {
    return [
      ready,
      tab.key,
      drill?.groupId ?? '',
      drill?.folderStack.join('|') ?? '',
      sync.tracksRevision,
      sync.favoritesRevision,
      sync.playlistsRevision,
      sync.rootsRevision,
    ].join('::');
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
        LibraryTabId.albums => TrackFilterDto.byAlbum(albumName: drill.groupId!),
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
      _ => const TrackFilterDto.all(),
    };
  }

  String _cacheSlotKey(LibraryTabId tab, LibraryDrillDown? drill) {
    return '${tab.key}::${drill?.groupId ?? ''}::${drill?.folderStack.join('|') ?? ''}';
  }

  void _commitSnapshot(_NativeLibViewSnapshot snap) {
    if (_viewCache.length >= 24 && !_viewCache.containsKey(snap.slotKey)) {
      _viewCache.remove(_viewCache.keys.first);
    }
    _viewCache[snap.slotKey] = snap;
    setState(() {
      _displayed = snap;
      _error = null;
      _loading = false;
    });
  }

  Future<void> _loadView({
    required LibraryTabId tab,
    required LibraryDrillDown? drill,
    bool append = false,
  }) async {
    if (!ref.read(engineBootstrapProvider).ready) return;
    final epoch = ++_loadEpoch;
    final slotKey = _cacheSlotKey(tab, drill);
    if (!append) {
      // Never wipe `_displayed` during tab/sub-item switch — eliminates empty-state flicker!
      if (_displayed == null) {
        setState(() {
          _loading = true;
          _error = null;
        });
      } else if (_error != null) {
        setState(() => _error = null);
      }
    }
    try {
      if (tab == LibraryTabId.folders && drill?.groupId == null) {
        final currentDir = (drill != null && drill.folderStack.isNotEmpty)
            ? drill.folderStack.last
            : null;
        if (append && currentDir != null && _displayed != null) {
          final existing = _displayed!;
          final page = await rust_lib.queryTracks(
            filter: TrackFilterDto.byFolder(dirPath: currentDir),
            page: PageRequestDto(
              offset: existing.tracks.length,
              limit: _pageSize,
            ),
          );
          if (!mounted || epoch != _loadEpoch) return;
          _commitSnapshot(
            _NativeLibViewSnapshot(
              slotKey: slotKey,
              tab: tab,
              drill: drill,
              tracks: [...existing.tracks, ...page.items],
              folderListing: existing.folderListing,
              hasMoreTracks: page.hasMore,
            ),
          );
          return;
        }
        final listing = await rust_lib.listFolderEntries(dirPath: currentDir);
        if (!mounted || epoch != _loadEpoch) return;
        _commitSnapshot(
          _NativeLibViewSnapshot(
            slotKey: slotKey,
            tab: tab,
            drill: drill,
            tracks: listing.tracks,
            folderListing: listing,
            hasMoreTracks: currentDir != null && listing.tracks.length >= 500,
          ),
        );
        return;
      }

      if (tab == LibraryTabId.playlists && drill == null) {
        final list = await rust_lib.listPlaylists();
        if (!mounted || epoch != _loadEpoch) return;
        _commitSnapshot(
          _NativeLibViewSnapshot(
            slotKey: slotKey,
            tab: tab,
            drill: drill,
            playlists: list,
          ),
        );
        return;
      }

      final groupKind = _groupKindForTab(tab);
      if (groupKind != null && drill == null) {
        final page = await rust_lib.queryGroups(
          kind: groupKind,
          page: const PageRequestDto(offset: 0, limit: 500),
        );
        if (!mounted || epoch != _loadEpoch) return;
        _commitSnapshot(
          _NativeLibViewSnapshot(
            slotKey: slotKey,
            tab: tab,
            drill: drill,
            groups: page.items,
          ),
        );
        return;
      }

      final existingTracks = append && _displayed != null
          ? _displayed!.tracks
          : const <TrackSummaryDto>[];
      final offset = append ? existingTracks.length : 0;
      final page = await rust_lib.queryTracks(
        filter: _trackFilterFor(tab, drill),
        page: PageRequestDto(offset: offset, limit: _pageSize),
      );
      if (!mounted || epoch != _loadEpoch) return;
      _commitSnapshot(
        _NativeLibViewSnapshot(
          slotKey: slotKey,
          tab: tab,
          drill: drill,
          tracks: append ? [...existingTracks, ...page.items] : page.items,
          hasMoreTracks: page.hasMore,
        ),
      );
    } catch (e) {
      if (!mounted || epoch != _loadEpoch) return;
      setState(() {
        _error = e.toString();
        _loading = false;
      });
    }
  }

  void _scheduleSearch(String query) {
    ref.read(shellNavigationProvider.notifier).setLibrarySearchQuery(query);
    _searchDebounce?.cancel();
    final trimmed = query.trim();
    if (trimmed.isEmpty) {
      setState(() {
        _searching = false;
        _searchResult = null;
      });
      return;
    }
    _searchDebounce = Timer(const Duration(milliseconds: 140), () {
      unawaited(_runSearch(trimmed));
    });
  }

  Future<void> _runSearch(String query) async {
    final epoch = ++_searchEpoch;
    setState(() => _searching = true);
    try {
      final res = await rust_lib.searchLibraryGrouped(
        query: query,
        limitPerGroup: 30,
      );
      if (!mounted || epoch != _searchEpoch) return;
      setState(() {
        _searchResult = res;
        _searching = false;
      });
    } catch (_) {
      if (!mounted || epoch != _searchEpoch) return;
      setState(() => _searching = false);
    }
  }

  Future<void> _playTrack({
    required LibraryTabId tab,
    required LibraryDrillDown? drill,
    required TrackSummaryDto track,
    required List<TrackSummaryDto> fallbackList,
    required int fallbackIndex,
  }) async {
    WindChimeHaptics.tap();
    if (tab == LibraryTabId.folders && drill?.groupId == null) {
      final dirPath =
          _displayed?.folderListing?.currentPath ??
          (drill != null && drill.folderStack.isNotEmpty
              ? drill.folderStack.last
              : null);
      if (dirPath != null && dirPath.isNotEmpty) {
        await rust_pb.setQueueFromFilter(
          filter: TrackFilterDto.byFolder(dirPath: dirPath),
          startTrackId: track.id,
        );
        return;
      }
      if (fallbackList.isNotEmpty) {
        await rust_pb.setQueueAndPlay(
          trackIds: Int64List.fromList(fallbackList.map((t) => t.id).toList()),
          startIndex: fallbackIndex,
        );
      }
      return;
    }
    await rust_pb.setQueueFromFilter(
      filter: _trackFilterFor(tab, drill),
      startTrackId: track.id,
    );
  }

  void _openTrackDetailSheet(int trackId, LibraryTabId tab, LibraryDrillDown? drill) {
    WindChimeHaptics.tap();
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (_) => _SimpleTrackDetailSheet(
        trackId: trackId,
        onMutated: () => unawaited(_loadView(tab: tab, drill: drill)),
      ),
    );
  }

  void _openCreatePlaylistDialog(LibraryTabId tab, LibraryDrillDown? drill) {
    WindChimeHaptics.tap();
    showDialog<void>(
      context: context,
      builder: (_) => _SimpleCreatePlaylistDialog(
        onMutated: () => unawaited(_loadView(tab: tab, drill: drill)),
      ),
    );
  }

  IconData _tabIconFor(LibraryTabId tab) {
    return switch (tab) {
      LibraryTabId.all => Icons.music_note_rounded,
      LibraryTabId.folders => Icons.folder_outlined,
      LibraryTabId.playlists => Icons.queue_music_rounded,
      LibraryTabId.favorites => Icons.favorite_outline_rounded,
      LibraryTabId.artists => Icons.person_outline_rounded,
      LibraryTabId.albums => Icons.album_outlined,
      LibraryTabId.albumArtists => Icons.people_outline_rounded,
      LibraryTabId.genres => Icons.local_offer_outlined,
      LibraryTabId.hiRes => Icons.high_quality_outlined,
      LibraryTabId.dsd => Icons.graphic_eq_rounded,
      LibraryTabId.externalTracks => Icons.drive_file_move_outlined,
    };
  }

  void _openTabOptionsSheet() {
    WindChimeHaptics.tap();
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (_) => const _NativeTabOptionsSheet(),
    );
  }

  void _openPlaylistOptionsSheet(
    PlaylistSummaryDto pl,
    LibraryTabId tab,
    LibraryDrillDown? drill,
  ) {
    WindChimeHaptics.tap();
    showModalBottomSheet<void>(
      context: context,
      builder: (_) => _NativePlaylistOptionsSheet(
        playlist: pl,
        onMutated: () => unawaited(_loadView(tab: tab, drill: drill)),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final visibleTabs = ref.watch(uiPrefsProvider.select((s) => s.visibleTabs));
    final activeTab = ref.watch(
      shellNavigationProvider.select((s) => s.activeLibraryTab),
    );
    final drill = ref.watch(
      shellNavigationProvider.select((s) => s.libraryDrillDown),
    );
    final searchOpen = ref.watch(
      shellNavigationProvider.select((s) => s.librarySearchOpen),
    );
    final sync = ref.watch(librarySyncProvider);
    final engineReady = ref.watch(
      engineBootstrapProvider.select((s) => s.ready),
    );
    final l10n = ref.watch(windChimeL10nProvider);
    final accent = Theme.of(context).colorScheme.primary;

    final effectiveTab = visibleTabs.contains(activeTab)
        ? activeTab
        : (visibleTabs.isNotEmpty ? visibleTabs.first : LibraryTabId.all);

    final nextKey = _computeLoadKey(effectiveTab, drill, sync, engineReady);
    if (engineReady && nextKey != _lastLoadKey) {
      _lastLoadKey = nextKey;
      final cached = _viewCache[_cacheSlotKey(effectiveTab, drill)];
      if (cached != null) {
        _displayed = cached;
      }
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          unawaited(_loadView(tab: effectiveTab, drill: drill));
        }
      });
    }

    final bool showCreateFab =
        !searchOpen && effectiveTab == LibraryTabId.playlists && drill == null;

    return Scaffold(
      backgroundColor: NativeUiColors.background,
      appBar: AppBar(
        leading: searchOpen
            ? IconButton(
                tooltip: l10n.back,
                onPressed: () {
                  WindChimeHaptics.tap();
                  _searchCtrl.clear();
                  setState(() {
                    _searchResult = null;
                    _searching = false;
                  });
                  ref
                      .read(shellNavigationProvider.notifier)
                      .setLibrarySearchOpen(false);
                },
                icon: const Icon(Icons.arrow_back_rounded),
              )
            : (drill != null
                  ? IconButton(
                      tooltip: l10n.back,
                      onPressed: () {
                        WindChimeHaptics.tap();
                        ref
                            .read(shellNavigationProvider.notifier)
                            .consumeBack();
                      },
                      icon: const Icon(Icons.arrow_back_rounded),
                    )
                  : null),
        title: searchOpen
            ? TextField(
                controller: _searchCtrl,
                autofocus: true,
                style: const TextStyle(
                  fontSize: 16,
                  color: NativeUiColors.textPrimary,
                ),
                decoration: InputDecoration(
                  hintText: l10n.searchInputHint,
                  hintStyle: const TextStyle(
                    fontSize: 15,
                    color: NativeUiColors.textMuted,
                  ),
                  border: InputBorder.none,
                ),
                onChanged: _scheduleSearch,
              )
            : Text(drill != null ? drill.title : l10n.libraryHeaderTitle),
        actions: [
          if (!searchOpen)
            IconButton(
              tooltip: l10n.searchLibrarySemantic,
              onPressed: () {
                WindChimeHaptics.tap();
                ref
                    .read(shellNavigationProvider.notifier)
                    .setLibrarySearchOpen(true);
              },
              icon: const Icon(Icons.search_rounded),
            )
          else if (_searchCtrl.text.isNotEmpty)
            IconButton(
              onPressed: () {
                _searchCtrl.clear();
                _scheduleSearch('');
              },
              icon: const Icon(Icons.close_rounded),
            ),
          if (!searchOpen)
            PopupMenuButton<String>(
              color: NativeUiColors.surfaceElevated,
              onSelected: (value) {
                WindChimeHaptics.tap();
                if (value == 'quick_scan') {
                  unawaited(rust_lib.startScan(fullRescan: false));
                } else if (value == 'full_scan') {
                  unawaited(rust_lib.startScan(fullRescan: true));
                } else if (value == 'tab_options') {
                  _openTabOptionsSheet();
                }
              },
              itemBuilder: (_) => [
                PopupMenuItem<String>(
                  value: 'tab_options',
                  child: Text(l10n.listOptions),
                ),
                PopupMenuItem<String>(
                  value: 'quick_scan',
                  child: Text(l10n.quickScan),
                ),
                PopupMenuItem<String>(
                  value: 'full_scan',
                  child: Text(l10n.fullRescan),
                ),
              ],
            ),
        ],
        bottom: const PreferredSize(
          preferredSize: Size.fromHeight(1),
          child: Divider(
            height: 1,
            thickness: 0.8,
            color: NativeUiColors.divider,
          ),
        ),
      ),
      floatingActionButton: showCreateFab
          ? FloatingActionButton.extended(
              backgroundColor: accent,
              foregroundColor: Theme.of(context).colorScheme.onPrimary,
              onPressed: () => _openCreatePlaylistDialog(effectiveTab, drill),
              icon: const Icon(Icons.add_rounded),
              label: Text(l10n.createPlaylistBtn),
            )
          : null,
      body: Column(
        children: [
          if (sync.scanning)
            LinearProgressIndicator(
              value: sync.total > 0
                  ? (sync.scanned / sync.total).clamp(0.0, 1.0)
                  : null,
              minHeight: 2,
              backgroundColor: NativeUiColors.divider,
              valueColor: AlwaysStoppedAnimation<Color>(accent),
            ),
          Expanded(
            child: searchOpen
                ? _buildSearchBody(l10n, accent)
                : Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      // Two-column design (简约 #6): Left vertical category rail showing ALL categories!
                      Container(
                        key: const ValueKey<String>('native_lib_category_rail'),
                        width: 86,
                        decoration: const BoxDecoration(
                          color: NativeUiColors.surface,
                          border: Border(
                            right: BorderSide(
                              color: NativeUiColors.divider,
                              width: 0.8,
                            ),
                          ),
                        ),
                        child: ListView.builder(
                          padding: const EdgeInsets.symmetric(vertical: 6),
                          itemCount: visibleTabs.length,
                          itemBuilder: (context, index) {
                            final tab = visibleTabs[index];
                            final selected = tab == effectiveTab;
                            return InkWell(
                              onTap: () {
                                WindChimeHaptics.tap();
                                ref
                                    .read(shellNavigationProvider.notifier)
                                    .selectLibraryTab(tab);
                              },
                              child: AnimatedContainer(
                                duration: const Duration(milliseconds: 160),
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 6,
                                  vertical: 11,
                                ),
                                decoration: BoxDecoration(
                                  color: selected
                                      ? accent.withValues(alpha: 0.14)
                                      : Colors.transparent,
                                  border: Border(
                                    left: BorderSide(
                                      color: selected
                                          ? accent
                                          : Colors.transparent,
                                      width: 3.0,
                                    ),
                                  ),
                                ),
                                child: Column(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Icon(
                                      _tabIconFor(tab),
                                      size: 19,
                                      color: selected
                                          ? accent
                                          : NativeUiColors.textSecondary,
                                    ),
                                    const SizedBox(height: 4),
                                    Text(
                                      l10n.libraryTabLabel(tab),
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      textAlign: TextAlign.center,
                                      style: TextStyle(
                                        fontSize: 11.5,
                                        fontWeight: selected
                                            ? FontWeight.w700
                                            : FontWeight.w500,
                                        color: selected
                                            ? accent
                                            : NativeUiColors.textSecondary,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            );
                          },
                        ),
                      ),
                      // Right songs / groups / playlists content pane
                      Expanded(
                        child: _buildLibraryBody(
                          effectiveTab,
                          drill,
                          l10n,
                          accent,
                        ),
                      ),
                    ],
                  ),
          ),
        ],
      ),
    );
  }

  Widget _buildSearchBody(WindChimeL10n l10n, Color accent) {
    if (_searchCtrl.text.trim().isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 28),
          child: Text(
            l10n.searchEmptyPromptHint,
            textAlign: TextAlign.center,
            style: const TextStyle(
              fontSize: 13.5,
              color: NativeUiColors.textSecondary,
            ),
          ),
        ),
      );
    }
    if (_searching) {
      return const Center(child: CircularProgressIndicator(strokeWidth: 2.5));
    }
    final res = _searchResult;
    if (res == null ||
        (res.tracks.isEmpty &&
            res.playlists.isEmpty &&
            res.albums.isEmpty &&
            res.artists.isEmpty &&
            res.genres.isEmpty &&
            res.folders.isEmpty)) {
      return Center(
        child: Text(
          l10n.searchNoResults,
          style: const TextStyle(color: NativeUiColors.textSecondary),
        ),
      );
    }

    final sections = <Widget>[];
    if (res.tracks.isNotEmpty) {
      sections.add(
        _searchHeader(l10n.searchSectionTracks, l10n.searchFromAllSongs),
      );
      for (int i = 0; i < res.tracks.length; i++) {
        final t = res.tracks[i];
        sections.add(
          _SimpleTrackTile(
            track: t,
            l10n: l10n,
            onTap: () {
              WindChimeHaptics.tap();
              unawaited(
                rust_pb.setQueueAndPlay(
                  trackIds: Int64List.fromList(
                    res.tracks.map((e) => e.id).toList(),
                  ),
                  startIndex: i,
                ),
              );
            },
            onTapDetail: () =>
                _openTrackDetailSheet(t.id, LibraryTabId.all, null),
          ),
        );
      }
    }

    void addScopedMatches(
      String modeLabel,
      List<SearchGroupMatchDto> groups,
      TrackFilterDto Function(SearchGroupMatchDto g) filterBuilder,
    ) {
      for (final g in groups) {
        if (g.matchedTracks.isEmpty) continue;
        sections.add(
          _searchHeader(modeLabel, l10n.searchFromLabel(g.title)),
        );
        for (final t in g.matchedTracks) {
          sections.add(
            _SimpleTrackTile(
              track: t,
              l10n: l10n,
              onTap: () {
                WindChimeHaptics.tap();
                unawaited(
                  rust_pb.setQueueFromFilter(
                    filter: filterBuilder(g),
                    startTrackId: t.id,
                  ),
                );
              },
              onTapDetail: () =>
                  _openTrackDetailSheet(t.id, LibraryTabId.all, null),
            ),
          );
        }
      }
    }

    addScopedMatches(
      l10n.libraryTabLabel(LibraryTabId.playlists),
      res.playlists,
      (g) => TrackFilterDto.byPlaylist(playlistId: int.tryParse(g.id) ?? 0),
    );
    addScopedMatches(
      l10n.libraryTabLabel(LibraryTabId.albums),
      res.albums,
      (g) => TrackFilterDto.byAlbum(albumName: g.id),
    );
    addScopedMatches(
      l10n.libraryTabLabel(LibraryTabId.artists),
      res.artists,
      (g) => TrackFilterDto.byArtist(artistId: int.tryParse(g.id) ?? 0),
    );
    addScopedMatches(
      l10n.libraryTabLabel(LibraryTabId.genres),
      res.genres,
      (g) => TrackFilterDto.byGenre(genre: g.id),
    );
    addScopedMatches(
      l10n.libraryTabLabel(LibraryTabId.folders),
      res.folders,
      (g) => TrackFilterDto.byFolder(dirPath: g.id),
    );

    return ListView(children: sections);
  }

  Widget _searchHeader(String left, String right) {
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 6),
      color: NativeUiColors.surface,
      child: Row(
        children: [
          Text(
            left,
            style: const TextStyle(
              fontSize: 12.5,
              fontWeight: FontWeight.w700,
              color: NativeUiColors.textPrimary,
            ),
          ),
          const Spacer(),
          Text(
            right,
            style: const TextStyle(
              fontSize: 11.5,
              color: NativeUiColors.textMuted,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildLibraryBody(
    LibraryTabId tab,
    LibraryDrillDown? drill,
    WindChimeL10n l10n,
    Color accent,
  ) {
    if (_error != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text(
            l10n.libraryLoadFailed(_error!),
            textAlign: TextAlign.center,
            style: const TextStyle(color: NativeUiColors.textSecondary),
          ),
        ),
      );
    }

    final snap = _displayed;
    if (snap == null) {
      return _loading
          ? const Center(child: CircularProgressIndicator(strokeWidth: 2.5))
          : const SizedBox.shrink();
    }

    final viewTab = snap.tab;
    final viewDrill = snap.drill;
    final tracks = snap.tracks;
    final groups = snap.groups;
    final playlists = snap.playlists;
    final folderListing = snap.folderListing;
    final hasMoreTracks = snap.hasMoreTracks;

    // 1. Folders view
    if (viewTab == LibraryTabId.folders && viewDrill?.groupId == null) {
      final listing = folderListing;
      if (listing == null ||
          (listing.folders.isEmpty &&
              listing.playlists.isEmpty &&
              tracks.isEmpty)) {
        return _emptyState(l10n.noTracksTitle, l10n.emptyGroupHint, l10n, false);
      }
      final folders = listing.folders;
      final pls = listing.playlists;
      final total = folders.length + pls.length + tracks.length;
      return NativeFastScrollbar(
        controller: _scrollController,
        child: ListView.builder(
          controller: _scrollController,
          itemExtent: _rowExtent,
          itemCount: total,
          itemBuilder: (context, index) {
            if (index < folders.length) {
              final f = folders[index];
              return ListTile(
                leading: const Icon(
                  Icons.folder_rounded,
                  color: NativeUiColors.textSecondary,
                ),
                title: Text(
                  f.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                trailing: Text(
                  '${f.trackCount}',
                  style: const TextStyle(
                    fontSize: 12,
                    color: NativeUiColors.textMuted,
                  ),
                ),
                onTap: () {
                  WindChimeHaptics.tap();
                  ref
                      .read(shellNavigationProvider.notifier)
                      .pushFolderPath(f.path, f.name);
                },
              );
            }
            final pIdx = index - folders.length;
            if (pIdx < pls.length) {
              final p = pls[pIdx];
              return ListTile(
                leading: const Icon(
                  Icons.playlist_play_rounded,
                  color: NativeUiColors.textSecondary,
                ),
                title: Text(
                  p.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                trailing: Text(
                  '${p.trackCount}',
                  style: const TextStyle(
                    fontSize: 12,
                    color: NativeUiColors.textMuted,
                  ),
                ),
                onTap: () {
                  WindChimeHaptics.tap();
                  ref
                      .read(shellNavigationProvider.notifier)
                      .pushLibraryGroup(
                        LibraryTabId.playlists,
                        '${p.playlistId}',
                        p.name,
                      );
                },
              );
            }
            final tIdx = pIdx - pls.length;
            final track = tracks[tIdx];
            return _SimpleTrackTile(
              track: track,
              l10n: l10n,
              onTap: () => unawaited(
                _playTrack(
                  tab: viewTab,
                  drill: viewDrill,
                  track: track,
                  fallbackList: tracks,
                  fallbackIndex: tIdx,
                ),
              ),
              onTapDetail: () =>
                  _openTrackDetailSheet(track.id, viewTab, viewDrill),
            );
          },
        ),
      );
    }

    // 2. Dual-zone Playlists view (Internal + External)
    if (viewTab == LibraryTabId.playlists && viewDrill == null) {
      final internal = playlists
          .where((p) => p.kind == PlaylistKindDto.internal)
          .toList(growable: false);
      final external = playlists
          .where((p) => p.kind == PlaylistKindDto.external_)
          .toList(growable: false);
      if (internal.isEmpty && external.isEmpty) {
        return _emptyState(
          l10n.noPlaylistsTitle,
          l10n.noPlaylistsHint,
          l10n,
          false,
        );
      }
      return ListView(
        padding: const EdgeInsets.only(bottom: 84),
        children: [
          if (internal.isNotEmpty) ...[
            _sectionHeader(l10n.internalPlaylistsSection),
            for (final pl in internal)
              ListTile(
                leading: WindChimePlaylistCoverCollage(
                  coverPaths: pl.coverPaths,
                  size: 42,
                  borderRadius: 8,
                  dividerColor: NativeUiColors.divider,
                  fallback: ColoredBox(
                    color: NativeUiColors.surfaceElevated,
                    child: Center(
                      child: Icon(
                        Icons.queue_music_rounded,
                        color: accent,
                        size: 20,
                      ),
                    ),
                  ),
                ),
                title: Text(
                  pl.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                subtitle: Text(
                  l10n.trackCountLabel(pl.trackCount),
                  style: const TextStyle(
                    fontSize: 12,
                    color: NativeUiColors.textMuted,
                  ),
                ),
                trailing: IconButton(
                  tooltip: l10n.playlistDetailSemantic,
                  onPressed: () =>
                      _openPlaylistOptionsSheet(pl, viewTab, viewDrill),
                  icon: const Icon(Icons.more_vert_rounded, size: 20),
                ),
                onTap: () {
                  WindChimeHaptics.tap();
                  ref
                      .read(shellNavigationProvider.notifier)
                      .pushLibraryGroup(
                        LibraryTabId.playlists,
                        '${pl.id}',
                        pl.name,
                      );
                },
              ),
          ],
          if (external.isNotEmpty) ...[
            _sectionHeader(l10n.externalPlaylistsSection),
            for (final pl in external)
              ListTile(
                leading: WindChimePlaylistCoverCollage(
                  coverPaths: pl.coverPaths,
                  size: 42,
                  borderRadius: 8,
                  dividerColor: NativeUiColors.divider,
                  fallback: const ColoredBox(
                    color: NativeUiColors.surfaceElevated,
                    child: Center(
                      child: Icon(
                        Icons.playlist_play_rounded,
                        color: NativeUiColors.textSecondary,
                        size: 20,
                      ),
                    ),
                  ),
                ),
                title: Text(
                  pl.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                subtitle: Text(
                  pl.sourceLabel != null && pl.sourceLabel!.isNotEmpty
                      ? l10n.playlistFromSource(pl.sourceLabel!)
                      : l10n.trackCountLabel(pl.trackCount),
                  style: const TextStyle(
                    fontSize: 12,
                    color: NativeUiColors.textMuted,
                  ),
                ),
                trailing: Text(
                  '${pl.trackCount}',
                  style: const TextStyle(
                    fontSize: 12,
                    color: NativeUiColors.textMuted,
                  ),
                ),
                onTap: () {
                  WindChimeHaptics.tap();
                  ref
                      .read(shellNavigationProvider.notifier)
                      .pushLibraryGroup(
                        LibraryTabId.playlists,
                        '${pl.id}',
                        pl.name,
                      );
                },
              ),
          ],
        ],
      );
    }

    // 3. Grouped tabs (Artist / Album / AlbumArtist / Genre)
    if (groups.isNotEmpty) {
      return NativeFastScrollbar(
        controller: _scrollController,
        child: ListView.builder(
          controller: _scrollController,
          itemExtent: _rowExtent,
          itemCount: groups.length,
          itemBuilder: (context, index) {
            final g = groups[index];
            final title = l10n.localizeGroupTitle(viewTab, g.title);
            return ListTile(
              leading: NativeCoverArt(
                coverPath: g.thumbCoverPath,
                size: 42,
                borderRadius: 6,
                cacheWidth: 96,
              ),
              title: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis),
              trailing: Text(
                l10n.trackCountLabel(g.trackCount),
                style: const TextStyle(
                  fontSize: 12,
                  color: NativeUiColors.textMuted,
                ),
              ),
              onTap: () {
                WindChimeHaptics.tap();
                ref
                    .read(shellNavigationProvider.notifier)
                    .pushLibraryGroup(viewTab, g.id, title);
              },
            );
          },
        ),
      );
    }

    // 4. Flat or drilled-down tracks list
    if (tracks.isEmpty) {
      return _emptyState(
        viewTab == LibraryTabId.favorites
            ? l10n.noFavoritesTitle
            : l10n.noTracksTitle,
        viewTab == LibraryTabId.favorites
            ? l10n.noFavoritesHint
            : (viewDrill != null ? l10n.emptyGroupHint : l10n.noTracksHint),
        l10n,
        viewTab == LibraryTabId.all && viewDrill == null,
      );
    }

    return NotificationListener<ScrollNotification>(
      onNotification: (n) {
        if (hasMoreTracks &&
            !_loading &&
            n.metrics.pixels >= n.metrics.maxScrollExtent - 320) {
          unawaited(_loadView(tab: viewTab, drill: viewDrill, append: true));
        }
        return false;
      },
      child: NativeFastScrollbar(
        controller: _scrollController,
        child: ListView.builder(
          controller: _scrollController,
          itemExtent: _rowExtent,
          itemCount: tracks.length,
          itemBuilder: (context, index) {
            final t = tracks[index];
            return _SimpleTrackTile(
              track: t,
              l10n: l10n,
              onTap: () => unawaited(
                _playTrack(
                  tab: viewTab,
                  drill: viewDrill,
                  track: t,
                  fallbackList: tracks,
                  fallbackIndex: index,
                ),
              ),
              onTapDetail: () =>
                  _openTrackDetailSheet(t.id, viewTab, viewDrill),
            );
          },
        ),
      ),
    );
  }

  Widget _sectionHeader(String label) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 6),
      child: Text(
        label,
        style: const TextStyle(
          fontSize: 12,
          fontWeight: FontWeight.w700,
          color: NativeUiColors.textMuted,
        ),
      ),
    );
  }

  Widget _emptyState(
    String title,
    String subtitle,
    WindChimeL10n l10n,
    bool showFolderBtn,
  ) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 28),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              title,
              style: const TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w600,
                color: NativeUiColors.textPrimary,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              subtitle,
              textAlign: TextAlign.center,
              style: const TextStyle(
                fontSize: 13,
                color: NativeUiColors.textSecondary,
              ),
            ),
            if (showFolderBtn) ...[
              const SizedBox(height: 16),
              FilledButton.tonal(
                onPressed: () {
                  ref
                      .read(shellNavigationProvider.notifier)
                      .setPage(ShellPageIndex.settings);
                  ref
                      .read(shellNavigationProvider.notifier)
                      .openSettingsSubPage(SettingsSubPage.folderManager);
                },
                child: Text(l10n.goToAddFolders),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _NativeTabOptionsSheet extends ConsumerWidget {
  const _NativeTabOptionsSheet();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tabs = ref.watch(uiPrefsProvider.select((s) => s.tabs));
    final l10n = ref.watch(windChimeL10nProvider);

    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * 0.72,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(18, 14, 12, 10),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      l10n.listOptions,
                      style: const TextStyle(
                        fontSize: 16.5,
                        fontWeight: FontWeight.w700,
                        color: NativeUiColors.textPrimary,
                      ),
                    ),
                  ),
                  IconButton(
                    onPressed: () => Navigator.of(context).pop(),
                    icon: const Icon(Icons.close_rounded),
                  ),
                ],
              ),
            ),
            const Divider(height: 1, color: NativeUiColors.divider),
            Flexible(
              child: ReorderableListView.builder(
                shrinkWrap: true,
                buildDefaultDragHandles: false,
                itemCount: tabs.length,
                onReorderItem: (oldIndex, newIndex) {
                  WindChimeHaptics.tick();
                  unawaited(
                    ref
                        .read(uiPrefsProvider.notifier)
                        .reorderLibraryTabs(oldIndex, newIndex),
                  );
                },
                itemBuilder: (context, index) {
                  final entry = tabs[index];
                  return ListTile(
                    key: ValueKey<LibraryTabId>(entry.id),
                    leading: ReorderableDragStartListener(
                      index: index,
                      child: const Icon(
                        Icons.drag_handle_rounded,
                        color: NativeUiColors.textMuted,
                      ),
                    ),
                    title: Text(l10n.libraryTabLabel(entry.id)),
                    trailing: Switch(
                      value: entry.enabled,
                      onChanged: (next) async {
                        WindChimeHaptics.tap();
                        final ok = await ref
                            .read(uiPrefsProvider.notifier)
                            .toggleLibraryTab(entry.id, next);
                        if (!ok) {
                          ref
                              .read(toastProvider.notifier)
                              .show(l10n.keepAtLeastOneTab);
                        }
                      },
                    ),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _NativeLibViewSnapshot {
  const _NativeLibViewSnapshot({
    required this.slotKey,
    required this.tab,
    required this.drill,
    this.tracks = const <TrackSummaryDto>[],
    this.groups = const <GroupSummaryDto>[],
    this.playlists = const <PlaylistSummaryDto>[],
    this.folderListing,
    this.hasMoreTracks = false,
  });

  final String slotKey;
  final LibraryTabId tab;
  final LibraryDrillDown? drill;
  final List<TrackSummaryDto> tracks;
  final List<GroupSummaryDto> groups;
  final List<PlaylistSummaryDto> playlists;
  final FolderListingDto? folderListing;
  final bool hasMoreTracks;
}

class _SimpleTrackTile extends StatelessWidget {
  const _SimpleTrackTile({
    required this.track,
    required this.l10n,
    required this.onTap,
    required this.onTapDetail,
  });

  final TrackSummaryDto track;
  final WindChimeL10n l10n;
  final VoidCallback onTap;
  final VoidCallback onTapDetail;

  @override
  Widget build(BuildContext context) {
    final artist = l10n.localizeArtist(track.artistDisplay);
    final spec = formatNativeAudioTag(
      sampleRateHz: track.sampleRateHz,
      bitDepth: track.bitDepth,
      formatName: '',
    );
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 0, 4, 0),
        child: Row(
          children: [
            NativeCoverArt(
              coverPath: track.thumbCoverPath,
              size: 44,
              borderRadius: 6,
              cacheWidth: 96,
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    track.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 14.5,
                      fontWeight: FontWeight.w500,
                      color: NativeUiColors.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    spec.isNotEmpty ? '$artist · $spec' : artist,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 12,
                      color: NativeUiColors.textSecondary,
                      fontFeatures: [FontFeature.tabularFigures()],
                    ),
                  ),
                ],
              ),
            ),
            IconButton(
              visualDensity: VisualDensity.compact,
              tooltip: l10n.trackDetailsLabel,
              onPressed: onTapDetail,
              icon: const Icon(
                Icons.more_vert_rounded,
                size: 19,
                color: NativeUiColors.textMuted,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _SimpleTrackDetailSheet extends ConsumerStatefulWidget {
  const _SimpleTrackDetailSheet({
    required this.trackId,
    required this.onMutated,
  });

  final int trackId;
  final VoidCallback onMutated;

  @override
  ConsumerState<_SimpleTrackDetailSheet> createState() =>
      _SimpleTrackDetailSheetState();
}

class _SimpleTrackDetailSheetState
    extends ConsumerState<_SimpleTrackDetailSheet> {
  TrackDetailDto? _detail;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    try {
      final d = await rust_lib.getTrackDetail(trackId: widget.trackId);
      if (mounted) {
        setState(() {
          _detail = d;
          _loading = false;
        });
      }
    } catch (_) {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _showAddToPlaylistDialog(
    TrackDetailDto d,
    WindChimeL10n l10n,
  ) async {
    final lists = (await rust_lib.listPlaylists())
        .where((p) => p.kind == PlaylistKindDto.internal)
        .toList(growable: false);
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(l10n.pickPlaylistTitle),
        content: lists.isEmpty
            ? Text(l10n.noPlaylistsHint)
            : SizedBox(
                width: 280,
                child: ListView.builder(
                  shrinkWrap: true,
                  itemCount: lists.length,
                  itemBuilder: (_, idx) {
                    final pl = lists[idx];
                    return ListTile(
                      dense: true,
                      title: Text(pl.name),
                      onTap: () async {
                        final added = await rust_lib.addTrackToPlaylist(
                          playlistId: pl.id,
                          trackId: d.id,
                        );
                        if (ctx.mounted) Navigator.of(ctx).pop();
                        if (mounted) {
                          ref
                              .read(toastProvider.notifier)
                              .show(
                                added
                                    ? l10n.addedToPlaylistToast(pl.name)
                                    : l10n.trackAlreadyInPlaylistToast(pl.name),
                              );
                        }
                      },
                    );
                  },
                ),
              ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: Text(l10n.cancel),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = ref.watch(windChimeL10nProvider);
    if (_loading) {
      return const SafeArea(
        child: SizedBox(
          height: 180,
          child: Center(child: CircularProgressIndicator(strokeWidth: 2.5)),
        ),
      );
    }
    final d = _detail;
    if (d == null) {
      return SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text(l10n.trackNotFound),
        ),
      );
    }

    final fileName = d.path.split(RegExp(r'[/\\]')).last;
    final spec = formatNativeAudioTag(
      sampleRateHz: d.sampleRateHz,
      bitDepth: d.bitDepth,
      formatName: d.codec.isNotEmpty ? d.codec : d.format.name,
    );

    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 16, 20, 20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              d.title,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                fontSize: 16.5,
                fontWeight: FontWeight.w700,
                color: NativeUiColors.textPrimary,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              '${l10n.localizeArtist(d.artistDisplay)} · ${l10n.localizeAlbum(d.albumName)}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                fontSize: 13,
                color: NativeUiColors.textSecondary,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              '$spec · ${formatDurationMs(d.durationMs.toInt())} · $fileName',
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                fontSize: 11.5,
                color: NativeUiColors.textMuted,
              ),
            ),
            const SizedBox(height: 14),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                ActionChip(
                  avatar: const Icon(Icons.playlist_add_rounded, size: 17),
                  label: Text(l10n.actionAppendToQueue),
                  onPressed: () async {
                    WindChimeHaptics.tap();
                    await rust_pb.appendToQueue(trackId: d.id);
                    if (context.mounted) Navigator.of(context).pop();
                    ref
                        .read(toastProvider.notifier)
                        .show(l10n.appendedToQueueToast);
                  },
                ),
                ActionChip(
                  avatar: const Icon(Icons.queue_play_next_rounded, size: 17),
                  label: Text(l10n.actionPlayNext),
                  onPressed: () async {
                    WindChimeHaptics.tap();
                    await rust_pb.insertPlayNext(trackId: d.id);
                    if (context.mounted) Navigator.of(context).pop();
                    ref
                        .read(toastProvider.notifier)
                        .show(l10n.insertedPlayNextToast);
                  },
                ),
                ActionChip(
                  avatar: const Icon(Icons.share_outlined, size: 17),
                  label: Text(l10n.actionShareTrack),
                  onPressed: () async {
                    WindChimeHaptics.tap();
                    final paths = await rust_lib.getTrackSharePaths(
                      trackId: d.id,
                    );
                    if (context.mounted) Navigator.of(context).pop();
                    if (paths.isEmpty) {
                      ref
                          .read(toastProvider.notifier)
                          .show(l10n.shareUnavailableToast);
                    } else {
                      await WindChimePlatformBridge.instance.shareFiles(paths);
                    }
                  },
                ),
                ActionChip(
                  avatar: const Icon(Icons.library_add_outlined, size: 17),
                  label: Text(l10n.actionAddToPlaylist),
                  onPressed: () => unawaited(_showAddToPlaylistDialog(d, l10n)),
                ),
                ActionChip(
                  avatar: const Icon(
                    Icons.delete_outline_rounded,
                    size: 17,
                    color: NativeUiColors.danger,
                  ),
                  label: Text(
                    l10n.actionDeleteTrack,
                    style: const TextStyle(color: NativeUiColors.danger),
                  ),
                  onPressed: () async {
                    final ok = await showDialog<bool>(
                      context: context,
                      builder: (ctx) => AlertDialog(
                        title: Text(l10n.confirmDeleteTrackTitle),
                        content: Text(l10n.confirmDeleteTrackMessage(d.title)),
                        actions: [
                          TextButton(
                            onPressed: () => Navigator.of(ctx).pop(false),
                            child: Text(l10n.cancel),
                          ),
                          FilledButton(
                            style: FilledButton.styleFrom(
                              backgroundColor: NativeUiColors.danger,
                              foregroundColor: Colors.white,
                            ),
                            onPressed: () => Navigator.of(ctx).pop(true),
                            child: Text(l10n.confirmDeleteTrackAction),
                          ),
                        ],
                      ),
                    );
                    if (ok != true) return;
                    try {
                      final report = await rust_lib.deleteTrackFiles(
                        trackId: d.id,
                      );
                      if (context.mounted) Navigator.of(context).pop();
                      ref
                          .read(toastProvider.notifier)
                          .show(
                            l10n.trackDeletedToast(
                              report.deletedLrcPath != null,
                            ),
                          );
                      widget.onMutated();
                    } catch (e) {
                      ref
                          .read(toastProvider.notifier)
                          .show(l10n.formatError(e));
                    }
                  },
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _SimpleCreatePlaylistDialog extends ConsumerStatefulWidget {
  const _SimpleCreatePlaylistDialog({required this.onMutated});

  final VoidCallback onMutated;

  @override
  ConsumerState<_SimpleCreatePlaylistDialog> createState() =>
      _SimpleCreatePlaylistDialogState();
}

class _SimpleCreatePlaylistDialogState
    extends ConsumerState<_SimpleCreatePlaylistDialog> {
  final TextEditingController _ctrl = TextEditingController();
  bool _busy = false;

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  Future<void> _create(WindChimeL10n l10n) async {
    final name = _ctrl.text.trim();
    if (name.isEmpty) {
      ref.read(toastProvider.notifier).show(l10n.playlistNameEmptyToast);
      return;
    }
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final created = await rust_lib.createPlaylist(name: name);
      if (!mounted) return;
      ref
          .read(toastProvider.notifier)
          .show(l10n.playlistCreatedToast(created.name));
      widget.onMutated();
      Navigator.of(context).pop();
    } catch (e) {
      if (mounted) {
        ref.read(toastProvider.notifier).show(l10n.formatError(e));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _import(WindChimeL10n l10n) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final path = await pickM3uPlaylistDocumentWithSaf();
      if (path == null || path.isEmpty) return;
      if (!isAllowedM3uPlaylistPath(path)) {
        if (mounted) {
          ref
              .read(toastProvider.notifier)
              .show(l10n.playlistImportedInvalidToast);
        }
        return;
      }
      final custom = _ctrl.text.trim();
      final rep = await rust_lib.importM3UAsInternalPlaylist(
        filePath: path,
        customName: custom.isNotEmpty ? custom : null,
      );
      if (!mounted) return;
      ref
          .read(toastProvider.notifier)
          .show(l10n.playlistImportedToast(rep.name, rep.matchedTracks));
      widget.onMutated();
      Navigator.of(context).pop();
    } catch (e) {
      if (mounted) {
        ref.read(toastProvider.notifier).show(l10n.formatError(e));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = ref.watch(windChimeL10nProvider);
    return AlertDialog(
      title: Text(l10n.createPlaylistTitle),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          TextField(
            controller: _ctrl,
            autofocus: true,
            decoration: InputDecoration(
              hintText: l10n.playlistNameHint,
              border: const OutlineInputBorder(),
            ),
            onSubmitted: (_) => unawaited(_create(l10n)),
          ),
          const SizedBox(height: 12),
          SizedBox(
            width: double.infinity,
            child: OutlinedButton.icon(
              onPressed: _busy ? null : () => unawaited(_import(l10n)),
              icon: const Icon(Icons.file_open_outlined, size: 18),
              label: Text(l10n.importPlaylistBtn),
            ),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(l10n.cancel),
        ),
        FilledButton(
          onPressed: _busy ? null : () => unawaited(_create(l10n)),
          child: Text(l10n.createBtn),
        ),
      ],
    );
  }
}

class _NativePlaylistOptionsSheet extends ConsumerWidget {
  const _NativePlaylistOptionsSheet({
    required this.playlist,
    required this.onMutated,
  });

  final PlaylistSummaryDto playlist;
  final VoidCallback onMutated;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = ref.watch(windChimeL10nProvider);
    return SafeArea(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          ListTile(
            title: Text(
              playlist.name,
              style: const TextStyle(fontWeight: FontWeight.w700),
            ),
            subtitle: Text(l10n.trackCountLabel(playlist.trackCount)),
          ),
          const Divider(height: 1, color: NativeUiColors.divider),
          ListTile(
            leading: const Icon(Icons.subdirectory_arrow_right_rounded),
            title: Text(
              '${l10n.exportPlaylistBtn} · ${l10n.exportPlaylistRelativeBtn}',
            ),
            onTap: () async {
              Navigator.of(context).pop();
              try {
                final outcome = await exportInternalPlaylistM3u(
                  playlist: playlist,
                  relativePaths: true,
                );
                if (outcome == PlaylistExportOutcome.exported) {
                  ref
                      .read(toastProvider.notifier)
                      .show(l10n.playlistExportedToast);
                } else if (outcome == PlaylistExportOutcome.empty) {
                  ref
                      .read(toastProvider.notifier)
                      .show(l10n.playlistExportEmptyToast);
                }
              } catch (e) {
                ref.read(toastProvider.notifier).show(l10n.formatError(e));
              }
            },
          ),
          ListTile(
            leading: const Icon(Icons.folder_open_rounded),
            title: Text(
              '${l10n.exportPlaylistBtn} · ${l10n.exportPlaylistAbsoluteBtn}',
            ),
            onTap: () async {
              Navigator.of(context).pop();
              try {
                final outcome = await exportInternalPlaylistM3u(
                  playlist: playlist,
                  relativePaths: false,
                );
                if (outcome == PlaylistExportOutcome.exported) {
                  ref
                      .read(toastProvider.notifier)
                      .show(l10n.playlistExportedToast);
                } else if (outcome == PlaylistExportOutcome.empty) {
                  ref
                      .read(toastProvider.notifier)
                      .show(l10n.playlistExportEmptyToast);
                }
              } catch (e) {
                ref.read(toastProvider.notifier).show(l10n.formatError(e));
              }
            },
          ),
          ListTile(
            leading: const Icon(Icons.edit_outlined),
            title: Text(l10n.renamePlaylistBtn),
            onTap: () async {
              Navigator.of(context).pop();
              final ctrl = TextEditingController(text: playlist.name);
              final next = await showDialog<String>(
                context: context,
                builder: (ctx) => AlertDialog(
                  title: Text(l10n.renamePlaylistBtn),
                  content: TextField(
                    controller: ctrl,
                    autofocus: true,
                    decoration: InputDecoration(
                      hintText: l10n.playlistNameHint,
                      border: const OutlineInputBorder(),
                    ),
                  ),
                  actions: [
                    TextButton(
                      onPressed: () => Navigator.of(ctx).pop(),
                      child: Text(l10n.cancel),
                    ),
                    FilledButton(
                      onPressed: () => Navigator.of(ctx).pop(ctrl.text.trim()),
                      child: Text(l10n.saveBtn),
                    ),
                  ],
                ),
              );
              ctrl.dispose();
              if (next == null || next.isEmpty) return;
              try {
                await rust_lib.renamePlaylist(
                  playlistId: playlist.id,
                  newName: next,
                );
                ref
                    .read(toastProvider.notifier)
                    .show(l10n.playlistRenamedToast);
                onMutated();
              } catch (e) {
                ref.read(toastProvider.notifier).show(l10n.formatError(e));
              }
            },
          ),
          ListTile(
            leading: const Icon(
              Icons.delete_outline_rounded,
              color: NativeUiColors.danger,
            ),
            title: Text(
              l10n.deletePlaylistBtn,
              style: const TextStyle(color: NativeUiColors.danger),
            ),
            onTap: () async {
              Navigator.of(context).pop();
              final ok = await showDialog<bool>(
                context: context,
                builder: (ctx) => AlertDialog(
                  title: Text(l10n.confirmDeletePlaylistTitle),
                  content: Text(l10n.confirmDeletePlaylistMessage(playlist.name)),
                  actions: [
                    TextButton(
                      onPressed: () => Navigator.of(ctx).pop(false),
                      child: Text(l10n.cancel),
                    ),
                    FilledButton(
                      style: FilledButton.styleFrom(
                        backgroundColor: NativeUiColors.danger,
                        foregroundColor: Colors.white,
                      ),
                      onPressed: () => Navigator.of(ctx).pop(true),
                      child: Text(l10n.deletePlaylistBtn),
                    ),
                  ],
                ),
              );
              if (ok != true) return;
              try {
                await rust_lib.deletePlaylist(playlistId: playlist.id);
                ref
                    .read(toastProvider.notifier)
                    .show(l10n.playlistDeletedToast);
                onMutated();
              } catch (e) {
                ref.read(toastProvider.notifier).show(l10n.formatError(e));
              }
            },
          ),
        ],
      ),
    );
  }
}
