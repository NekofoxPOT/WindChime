import 'dart:async';
import 'dart:math' as math;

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
import 'package:windchime/ui/agile_ui/agile_ui_theme.dart';
import 'package:windchime/ui/agile_ui/widgets/agile_spring_scroll.dart';
import 'package:windchime/core/utils/windchime_formatters.dart';
import 'package:windchime/ui/shared/windchime_icons.dart';
import 'package:windchime/ui/shared/playlist_cover_collage.dart';

/// Page 1 (`文件管理` / Library) for `agile_ui` (灵动), faithfully adapted from
/// `angle_ui/index.html`, `css/style.css`, and `js/library.js`:
///
/// - Bold `26px` `文件管理` header + Search + `⋮` dropdown (`#1C1C1E`: 快速扫描 / 完整扫描 / 创建播放列表).
/// - White-active pill `.file_tab_bar` (swaps cleanly to `.sub_header` with `<` back chevron inside groups).
/// - `66px` group rows with `46×46` rounded-`12` dark icon squares + `›` chevron;
///   `62px` song rows with numeric index, title/artist, and `ⓘ` info circle button.
/// - Tapping any song plays it and blooms open `AgilePlayerOverlay` from `.mini_disc`!
/// - Exact `#141414` `#song_sheet` bottom sheet with `72×72` cover, full metadata table,
///   white `立即播放` primary button, plus quick queue/share/playlist/delete actions.
class AgileLibraryPage extends ConsumerStatefulWidget {
  const AgileLibraryPage({
    super.key,
    required this.onOpenPlayer,
    required this.onOpenSettingsFolders,
  });

  final VoidCallback onOpenPlayer;
  final VoidCallback onOpenSettingsFolders;

  @override
  ConsumerState<AgileLibraryPage> createState() => _AgileLibraryPageState();
}

class _AgileLibraryPageState extends ConsumerState<AgileLibraryPage>
    with AutomaticKeepAliveClientMixin, TickerProviderStateMixin {
  static const int _pageSize = 200;
  static const double _songRowExtent = 62.0;
  static const double _groupRowExtent = 66.0;

  final TextEditingController _searchCtrl = TextEditingController();
  Timer? _searchDebounce;

  bool _moreMenuOpen = false;
  bool _loading = false;
  String? _error;
  String _lastLoadKey = '';
  int _loadEpoch = 0;

  // Directional 一镜到底 transition tracking across Library tabs & drill-downs
  LibraryTabId _lastTransitionTab = LibraryTabId.all;
  int _lastDrillDepth = 0;
  int _contentSlideDir = 1;
  bool _contentIsDrill = false;

  /// Atomic rendered snapshot (prevents 1-frame blank/empty flash when switching tabs or sub-items — Agile #8!).
  _AgileLibViewSnapshot? _displayed;
  final Map<String, _AgileLibViewSnapshot> _viewCache =
      <String, _AgileLibViewSnapshot>{};

  bool _searching = false;
  GroupedSearchResultDto? _searchResult;
  int _searchEpoch = 0;

  @override
  bool get wantKeepAlive => true;

  @override
  void dispose() {
    _searchDebounce?.cancel();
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

  IconData _groupIconFor(LibraryTabId tab) {
    return switch (tab) {
      LibraryTabId.folders => Icons.folder_outlined,
      LibraryTabId.playlists => Icons.queue_music_rounded,
      LibraryTabId.artists => Icons.person_outline_rounded,
      LibraryTabId.albums => Icons.album_outlined,
      LibraryTabId.albumArtists => Icons.people_outline_rounded,
      LibraryTabId.genres => Icons.local_offer_outlined,
      _ => Icons.music_note_rounded,
    };
  }

  String _cacheSlotKey(LibraryTabId tab, LibraryDrillDown? drill) {
    return '${tab.key}::${drill?.groupId ?? ''}::${drill?.folderStack.join('|') ?? ''}';
  }

  void _commitSnapshot(_AgileLibViewSnapshot snap) {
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
      // Never wipe `_displayed` during tab/sub-item transitions — eliminates all flicker!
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
            _AgileLibViewSnapshot(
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
          _AgileLibViewSnapshot(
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
          _AgileLibViewSnapshot(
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
          _AgileLibViewSnapshot(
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
        _AgileLibViewSnapshot(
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
        widget.onOpenPlayer();
        return;
      }
      if (fallbackList.isNotEmpty) {
        await rust_pb.setQueueAndPlay(
          trackIds: Int64List.fromList(fallbackList.map((t) => t.id).toList()),
          startIndex: fallbackIndex,
        );
        widget.onOpenPlayer();
      }
      return;
    }
    await rust_pb.setQueueFromFilter(
      filter: _trackFilterFor(tab, drill),
      startTrackId: track.id,
    );
    widget.onOpenPlayer();
  }

  void _openSongSheet(
    TrackSummaryDto track,
    LibraryTabId tab,
    LibraryDrillDown? drill,
    VoidCallback onPlayNow,
  ) {
    WindChimeHaptics.tap();
    showAgileSpringModalSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (_) => _AgileSongInfoSheet(
        trackId: track.id,
        onPlayNow: onPlayNow,
        onMutated: () => unawaited(_loadView(tab: tab, drill: drill)),
      ),
    );
  }

  void _openCreatePlaylistDialog(LibraryTabId tab, LibraryDrillDown? drill) {
    WindChimeHaptics.tap();
    final ctrl = TextEditingController();
    showDialog<void>(
      context: context,
      builder: (ctx) {
        final l10n = ref.read(windChimeL10nProvider);
        return AlertDialog(
          title: Text(l10n.createPlaylistTitle),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: ctrl,
                autofocus: true,
                decoration: InputDecoration(
                  hintText: l10n.playlistNameHint,
                  border: const OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 12),
              SizedBox(
                width: double.infinity,
                child: OutlinedButton.icon(
                  onPressed: () async {
                    final path = await pickM3uPlaylistDocumentWithSaf();
                    if (path == null || path.isEmpty) return;
                    if (!isAllowedM3uPlaylistPath(path)) {
                      ref
                          .read(toastProvider.notifier)
                          .show(l10n.playlistImportedInvalidToast);
                      return;
                    }
                    try {
                      final custom = ctrl.text.trim();
                      final rep = await rust_lib.importM3UAsInternalPlaylist(
                        filePath: path,
                        customName: custom.isNotEmpty ? custom : null,
                      );
                      if (ctx.mounted) Navigator.of(ctx).pop();
                      ref
                          .read(toastProvider.notifier)
                          .show(
                            l10n.playlistImportedToast(
                              rep.name,
                              rep.matchedTracks,
                            ),
                          );
                      unawaited(_loadView(tab: tab, drill: drill));
                    } catch (e) {
                      ref
                          .read(toastProvider.notifier)
                          .show(l10n.formatError(e));
                    }
                  },
                  icon: const Icon(Icons.file_open_outlined, size: 18),
                  label: Text(l10n.importPlaylistBtn),
                ),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(),
              child: Text(l10n.cancel),
            ),
            FilledButton(
              onPressed: () async {
                final name = ctrl.text.trim();
                if (name.isEmpty) {
                  ref
                      .read(toastProvider.notifier)
                      .show(l10n.playlistNameEmptyToast);
                  return;
                }
                try {
                  final created = await rust_lib.createPlaylist(name: name);
                  if (ctx.mounted) Navigator.of(ctx).pop();
                  ref
                      .read(toastProvider.notifier)
                      .show(l10n.playlistCreatedToast(created.name));
                  unawaited(_loadView(tab: tab, drill: drill));
                } catch (e) {
                  ref.read(toastProvider.notifier).show(l10n.formatError(e));
                }
              },
              child: Text(l10n.createBtn),
            ),
          ],
        );
      },
    ).then((_) => ctrl.dispose());
  }

  void _openPlaylistMenu(
    PlaylistSummaryDto pl,
    LibraryTabId tab,
    LibraryDrillDown? drill,
  ) {
    final l10n = ref.read(windChimeL10nProvider);
    showAgileSpringModalSheet<void>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 18),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      pl.name,
                      style: const TextStyle(
                        fontSize: 17,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  AgileIconButton(
                    size: 36,
                    iconSize: 20,
                    icon: Icons.close_rounded,
                    onTap: () => Navigator.of(ctx).pop(),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              _sheetActionBtn(
                label:
                    '${l10n.exportPlaylistBtn} · ${l10n.exportPlaylistRelativeBtn}',
                onTap: () async {
                  Navigator.of(ctx).pop();
                  try {
                    final outcome = await exportInternalPlaylistM3u(
                      playlist: pl,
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
              const SizedBox(height: 8),
              _sheetActionBtn(
                label:
                    '${l10n.exportPlaylistBtn} · ${l10n.exportPlaylistAbsoluteBtn}',
                onTap: () async {
                  Navigator.of(ctx).pop();
                  try {
                    final outcome = await exportInternalPlaylistM3u(
                      playlist: pl,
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
              const SizedBox(height: 8),
              _sheetActionBtn(
                label: l10n.renamePlaylistBtn,
                onTap: () async {
                  Navigator.of(ctx).pop();
                  final ctrl = TextEditingController(text: pl.name);
                  final next = await showDialog<String>(
                    context: context,
                    builder: (dCtx) => AlertDialog(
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
                          onPressed: () => Navigator.of(dCtx).pop(),
                          child: Text(l10n.cancel),
                        ),
                        FilledButton(
                          onPressed: () =>
                              Navigator.of(dCtx).pop(ctrl.text.trim()),
                          child: Text(l10n.saveBtn),
                        ),
                      ],
                    ),
                  );
                  ctrl.dispose();
                  if (next == null || next.isEmpty) return;
                  await rust_lib.renamePlaylist(
                    playlistId: pl.id,
                    newName: next,
                  );
                  ref
                      .read(toastProvider.notifier)
                      .show(l10n.playlistRenamedToast);
                  unawaited(_loadView(tab: tab, drill: drill));
                },
              ),
              const SizedBox(height: 8),
              _sheetActionBtn(
                label: l10n.deletePlaylistBtn,
                danger: true,
                onTap: () async {
                  Navigator.of(ctx).pop();
                  await rust_lib.deletePlaylist(playlistId: pl.id);
                  ref
                      .read(toastProvider.notifier)
                      .show(l10n.playlistDeletedToast);
                  unawaited(_loadView(tab: tab, drill: drill));
                },
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _sheetActionBtn({
    required String label,
    required VoidCallback onTap,
    bool danger = false,
  }) {
    return AgileSpringPress(
      pressedScale: 0.95,
      child: GestureDetector(
        onTap: onTap,
        child: Container(
          height: 46,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(14),
            color: danger ? AgileUiColors.dangerBg : AgileUiColors.surface,
          ),
          alignment: Alignment.center,
          child: Text(
            label,
            style: TextStyle(
              fontSize: 14.5,
              fontWeight: FontWeight.w600,
              color: danger ? AgileUiColors.dangerText : AgileUiColors.text,
            ),
          ),
        ),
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
    final currentTrackId = ref.watch(
      playbackProvider.select((s) => s.track?.id),
    );
    final sync = ref.watch(librarySyncProvider);
    final engineReady = ref.watch(
      engineBootstrapProvider.select((s) => s.ready),
    );
    final l10n = ref.watch(windChimeL10nProvider);
    final accent = Theme.of(context).colorScheme.primary;
    final media = MediaQuery.of(context);
    final topPad = math.max(media.padding.top, 34.0);
    final bottomPad = media.padding.bottom + 78.0 + 18.0;

    final effectiveTab = visibleTabs.contains(activeTab)
        ? activeTab
        : (visibleTabs.isNotEmpty ? visibleTabs.first : LibraryTabId.all);

    final int nextDrillDepth = drill == null
        ? 0
        : (drill.groupId != null
              ? drill.folderStack.length + 1
              : drill.folderStack.length);
    if (effectiveTab != _lastTransitionTab ||
        nextDrillDepth != _lastDrillDepth) {
      if (effectiveTab == _lastTransitionTab &&
          nextDrillDepth != _lastDrillDepth) {
        _contentIsDrill = true;
        _contentSlideDir = nextDrillDepth > _lastDrillDepth ? 1 : -1;
      } else if (nextDrillDepth > 0 && _lastDrillDepth == 0) {
        _contentIsDrill = true;
        _contentSlideDir = 1;
      } else if (nextDrillDepth == 0 && _lastDrillDepth > 0) {
        _contentIsDrill = true;
        _contentSlideDir = -1;
      } else {
        final prevIdx = visibleTabs.indexOf(_lastTransitionTab);
        final nextIdx = visibleTabs.indexOf(effectiveTab);
        _contentIsDrill = false;
        _contentSlideDir = (nextIdx >= prevIdx) ? 1 : -1;
      }
      _lastTransitionTab = effectiveTab;
      _lastDrillDepth = nextDrillDepth;
    }

    final nextKey = _computeLoadKey(effectiveTab, drill, sync, engineReady);
    if (engineReady && nextKey != _lastLoadKey) {
      _lastLoadKey = nextKey;
      // If we already cached this tab/sub-item, display it synchronously on Frame 0!
      final slotKey = _cacheSlotKey(effectiveTab, drill);
      final cached = _viewCache[slotKey];
      if (cached != null) {
        _displayed = cached;
      }
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          unawaited(_loadView(tab: effectiveTab, drill: drill));
        }
      });
    }

    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      onTap: () {
        if (_moreMenuOpen) setState(() => _moreMenuOpen = false);
      },
      child: ColoredBox(
        color: AgileUiColors.bg,
        child: Stack(
          fit: StackFit.expand,
          children: [
            Column(
              children: [
                // `.page_header`: bold 26px `文件管理` + Search + `⋮` More (smoothly animated!)
                Padding(
                  padding: EdgeInsets.fromLTRB(22, topPad + 8, 16, 6),
                  child: AnimatedSwitcher(
                    duration: const Duration(milliseconds: 240),
                    switchInCurve: Curves.linear,
                    switchOutCurve: Curves.linear,
                    transitionBuilder: (child, anim) {
                      final fade = CurvedAnimation(
                        parent: anim,
                        curve: Curves.easeOut,
                        reverseCurve: Curves.easeIn,
                      );
                      final slide = CurvedAnimation(
                        parent: anim,
                        curve: AgileUiMotion.springOvershoot,
                        reverseCurve: Curves.easeInCubic,
                      );
                      return FadeTransition(
                        opacity: fade,
                        child: SlideTransition(
                          position: Tween<Offset>(
                            begin: const Offset(0.04, 0),
                            end: Offset.zero,
                          ).animate(slide),
                          child: child,
                        ),
                      );
                    },
                    child: searchOpen
                        ? Row(
                            key: const ValueKey<String>(
                              'agile_lib_header_search',
                            ),
                            children: [
                              AgileIconButton(
                                icon: Icons.arrow_back_rounded,
                                onTap: () {
                                  _searchCtrl.clear();
                                  setState(() {
                                    _searchResult = null;
                                    _searching = false;
                                  });
                                  ref
                                      .read(shellNavigationProvider.notifier)
                                      .setLibrarySearchOpen(false);
                                },
                              ),
                              const SizedBox(width: 4),
                              Expanded(
                                child: TextField(
                                  controller: _searchCtrl,
                                  autofocus: true,
                                  style: const TextStyle(
                                    fontSize: 16,
                                    color: AgileUiColors.text,
                                  ),
                                  decoration: InputDecoration(
                                    isDense: true,
                                    border: InputBorder.none,
                                    hintText: l10n.searchInputHint,
                                    hintStyle: const TextStyle(
                                      fontSize: 15,
                                      color: AgileUiColors.textSub,
                                    ),
                                  ),
                                  onChanged: _scheduleSearch,
                                ),
                              ),
                              if (_searchCtrl.text.isNotEmpty)
                                AgileIconButton(
                                  icon: Icons.close_rounded,
                                  iconSize: 20,
                                  onTap: () {
                                    _searchCtrl.clear();
                                    _scheduleSearch('');
                                  },
                                ),
                            ],
                          )
                        : Row(
                            key: const ValueKey<String>(
                              'agile_lib_header_title',
                            ),
                            children: [
                              Expanded(
                                child: Text(
                                  l10n.isEn ? 'Files' : '文件管理',
                                  style: const TextStyle(
                                    fontSize: 26,
                                    fontWeight: FontWeight.w700,
                                    letterSpacing: 0.2,
                                    color: AgileUiColors.text,
                                  ),
                                ),
                              ),
                              AgileIconButton(
                                icon: Icons.search_rounded,
                                iconSize: 22,
                                semanticLabel: l10n.searchLibrarySemantic,
                                onTap: () {
                                  WindChimeHaptics.tap();
                                  setState(() => _moreMenuOpen = false);
                                  ref
                                      .read(shellNavigationProvider.notifier)
                                      .setLibrarySearchOpen(true);
                                },
                              ),
                              AgileIconButton(
                                key: const ValueKey<String>(
                                  'agile_library_more_btn',
                                ),
                                icon: Icons.more_vert_rounded,
                                iconSize: 22,
                                onTap: () {
                                  WindChimeHaptics.tap();
                                  setState(() => _moreMenuOpen = !_moreMenuOpen);
                                },
                              ),
                            ],
                          ),
                  ),
                ),

                // `.sub_header` when inside group/folder; otherwise `.file_tab_bar`
                if (!searchOpen)
                  AnimatedSwitcher(
                    duration: const Duration(milliseconds: 260),
                    switchInCurve: Curves.linear,
                    switchOutCurve: Curves.linear,
                    transitionBuilder: (child, anim) {
                      final fade = CurvedAnimation(
                        parent: anim,
                        curve: Curves.easeOut,
                        reverseCurve: Curves.easeIn,
                      );
                      final slide = CurvedAnimation(
                        parent: anim,
                        curve: AgileUiMotion.springOvershoot,
                        reverseCurve: Curves.easeInCubic,
                      );
                      return FadeTransition(
                        opacity: fade,
                        child: SlideTransition(
                          position: Tween<Offset>(
                            begin: Offset(_contentSlideDir * 0.08, 0),
                            end: Offset.zero,
                          ).animate(slide),
                          child: child,
                        ),
                      );
                    },
                    child: drill != null
                        ? Padding(
                            key: const ValueKey<String>('agile_lib_subheader'),
                            padding: const EdgeInsets.fromLTRB(10, 2, 14, 4),
                            child: Row(
                              children: [
                                AgileIconButton(
                                  icon: Icons.chevron_left_rounded,
                                  iconSize: 26,
                                  onTap: () {
                                    WindChimeHaptics.tap();
                                    if (drill.tab == LibraryTabId.folders &&
                                        drill.folderStack.length > 1) {
                                      ref
                                          .read(
                                            shellNavigationProvider.notifier,
                                          )
                                          .jumpFolderBreadcrumb(
                                            drill.folderStack.length - 2,
                                          );
                                    } else {
                                      ref
                                          .read(
                                            shellNavigationProvider.notifier,
                                          )
                                          .consumeBack();
                                    }
                                  },
                                ),
                                const SizedBox(width: 4),
                                Expanded(
                                  child: Text(
                                    drill.folderStack.isNotEmpty
                                        ? drill.folderStack
                                              .map(
                                                (p) =>
                                                    p
                                                        .split(RegExp(r'[/\\]'))
                                                        .where(
                                                          (s) => s.isNotEmpty,
                                                        )
                                                        .lastOrNull ??
                                                    p,
                                              )
                                              .join(' / ')
                                        : drill.title,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                      fontSize: 15,
                                      fontWeight: FontWeight.w600,
                                      color: AgileUiColors.text,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          )
                        : SizedBox(
                            key: const ValueKey<String>('agile_lib_tabbar'),
                            height: 44,
                            child: ListView.separated(
                              scrollDirection: Axis.horizontal,
                              physics: const BouncingScrollPhysics(
                                parent: AlwaysScrollableScrollPhysics(),
                              ),
                              padding: const EdgeInsets.fromLTRB(18, 4, 18, 8),
                              itemCount: visibleTabs.length,
                              separatorBuilder: (_, _) =>
                                  const SizedBox(width: 8),
                              itemBuilder: (context, index) {
                                final tab = visibleTabs[index];
                                final active = tab == effectiveTab;
                                return AgileSpringPress(
                                  pressedScale: 0.92,
                                  child: GestureDetector(
                                    onTap: () {
                                      WindChimeHaptics.tap();
                                      ref
                                          .read(
                                            shellNavigationProvider.notifier,
                                          )
                                          .selectLibraryTab(tab);
                                    },
                                    child: AnimatedScale(
                                      scale: active ? 1.04 : 1.0,
                                      duration: const Duration(
                                        milliseconds: 240,
                                      ),
                                      curve: AgileUiMotion.springSnap,
                                      child: AnimatedContainer(
                                        duration: const Duration(
                                          milliseconds: 220,
                                        ),
                                        curve: AgileUiMotion.springOvershoot,
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 14,
                                          vertical: 7,
                                        ),
                                        decoration: BoxDecoration(
                                          borderRadius: BorderRadius.circular(
                                            999,
                                          ),
                                          color: active
                                              ? AgileUiColors.text
                                              : AgileUiColors.surface,
                                        ),
                                        alignment: Alignment.center,
                                        child: Text(
                                          l10n.libraryTabLabel(tab),
                                          style: TextStyle(
                                            fontSize: 13,
                                            fontWeight: active
                                                ? FontWeight.w600
                                                : FontWeight.w500,
                                            color: active
                                                ? const Color(0xFF000000)
                                                : AgileUiColors.textSub,
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                );
                              },
                            ),
                          ),
                  ),

                if (sync.scanning)
                  LinearProgressIndicator(
                    value: sync.total > 0
                        ? (sync.scanned / sync.total).clamp(0.0, 1.0)
                        : null,
                    minHeight: 2,
                    backgroundColor: AgileUiColors.line,
                    valueColor: AlwaysStoppedAnimation<Color>(accent),
                  ),

                // Main scrollable list with directional 一镜到底 spring transitions
                Expanded(
                  child: searchOpen
                      ? _buildSearchBody(
                          l10n,
                          accent,
                          currentTrackId,
                          bottomPad,
                        )
                      : _buildContentSwitcher(
                          effectiveTab,
                          drill,
                          l10n,
                          accent,
                          currentTrackId,
                          bottomPad,
                        ),
                ),
              ],
            ),

            // Top-right `#file_more_menu` origin-anchored spring dropdown (`#1C1C1E`)
            Positioned(
              top: topPad + 54,
              right: 16,
              child: IgnorePointer(
                ignoring: !_moreMenuOpen,
                child: AnimatedOpacity(
                  opacity: _moreMenuOpen ? 1.0 : 0.0,
                  duration: const Duration(milliseconds: 160),
                  child: AnimatedScale(
                    alignment: Alignment.topRight,
                    scale: _moreMenuOpen ? 1.0 : 0.72,
                    duration: Duration(milliseconds: _moreMenuOpen ? 280 : 180),
                    curve: _moreMenuOpen
                        ? AgileUiMotion.springSnap
                        : Curves.easeInCubic,
                    child: Container(
                      key: const ValueKey<String>('agile_library_more_menu'),
                      width: 156,
                      padding: const EdgeInsets.all(6),
                      decoration: BoxDecoration(
                        color: AgileUiColors.menuBg,
                        borderRadius: BorderRadius.circular(14),
                        border: Border.all(
                          color: AgileUiColors.line,
                          width: 1.0,
                        ),
                        boxShadow: const [
                          BoxShadow(
                            color: Color.fromRGBO(0, 0, 0, 0.60),
                            offset: Offset(0, 12),
                            blurRadius: 40,
                          ),
                        ],
                      ),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          _menuTile(
                            Icons.add_rounded,
                            l10n.createPlaylistBtn,
                            () {
                              setState(() => _moreMenuOpen = false);
                              _openCreatePlaylistDialog(effectiveTab, drill);
                            },
                          ),
                          _menuTile(
                            Icons.refresh_rounded,
                            l10n.quickScan,
                            () {
                              setState(() => _moreMenuOpen = false);
                              unawaited(rust_lib.startScan(fullRescan: false));
                            },
                          ),
                          _menuTile(
                            Icons.manage_search_rounded,
                            l10n.fullRescan,
                            () {
                              setState(() => _moreMenuOpen = false);
                              unawaited(rust_lib.startScan(fullRescan: true));
                            },
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _menuTile(IconData icon, String label, VoidCallback onTap) {
    return AgileSpringPress(
      pressedScale: 0.95,
      child: InkWell(
        borderRadius: BorderRadius.circular(10),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
          child: Row(
            children: [
              Icon(icon, size: 18, color: AgileUiColors.textSub),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 14.5,
                    color: AgileUiColors.text,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildSearchBody(
    WindChimeL10n l10n,
    Color accent,
    int? currentTrackId,
    double bottomPad,
  ) {
    if (_searchCtrl.text.trim().isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 28),
          child: Text(
            l10n.searchEmptyPromptHint,
            textAlign: TextAlign.center,
            style: const TextStyle(fontSize: 13, color: AgileUiColors.textSub),
          ),
        ),
      );
    }
    if (_searching) {
      return const Center(child: CircularProgressIndicator(strokeWidth: 2));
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
          style: const TextStyle(fontSize: 13, color: AgileUiColors.textSub),
        ),
      );
    }

    final rows = <Widget>[];
    if (res.tracks.isNotEmpty) {
      rows.add(_searchSectionHeader(l10n.searchSectionTracks, l10n.searchFromAllSongs));
      for (int i = 0; i < res.tracks.length; i++) {
        final t = res.tracks[i];
        void play() {
          unawaited(
            rust_pb.setQueueAndPlay(
              trackIds: Int64List.fromList(
                res.tracks.map((e) => e.id).toList(),
              ),
              startIndex: i,
            ),
          );
          widget.onOpenPlayer();
        }
        rows.add(
          _AgileSongRow(
            index: i,
            track: t,
            isPlaying: currentTrackId == t.id,
            accent: accent,
            l10n: l10n,
            onTap: play,
            onTapInfo: () => _openSongSheet(t, LibraryTabId.all, null, play),
          ),
        );
      }
    }

    void addScoped(
      String label,
      List<SearchGroupMatchDto> groups,
      TrackFilterDto Function(SearchGroupMatchDto g) filterOf,
    ) {
      for (final g in groups) {
        if (g.matchedTracks.isEmpty) continue;
        rows.add(_searchSectionHeader(label, l10n.searchFromLabel(g.title)));
        for (int i = 0; i < g.matchedTracks.length; i++) {
          final t = g.matchedTracks[i];
          void play() {
            unawaited(
              rust_pb.setQueueFromFilter(filter: filterOf(g), startTrackId: t.id),
            );
            widget.onOpenPlayer();
          }
          rows.add(
            _AgileSongRow(
              index: i,
              track: t,
              isPlaying: currentTrackId == t.id,
              accent: accent,
              l10n: l10n,
              onTap: play,
              onTapInfo: () => _openSongSheet(t, LibraryTabId.all, null, play),
            ),
          );
        }
      }
    }

    addScoped(
      l10n.libraryTabLabel(LibraryTabId.playlists),
      res.playlists,
      (g) => TrackFilterDto.byPlaylist(playlistId: int.tryParse(g.id) ?? 0),
    );
    addScoped(
      l10n.libraryTabLabel(LibraryTabId.albums),
      res.albums,
      (g) => TrackFilterDto.byAlbum(albumName: g.id),
    );
    addScoped(
      l10n.libraryTabLabel(LibraryTabId.artists),
      res.artists,
      (g) => TrackFilterDto.byArtist(artistId: int.tryParse(g.id) ?? 0),
    );
    addScoped(
      l10n.libraryTabLabel(LibraryTabId.genres),
      res.genres,
      (g) => TrackFilterDto.byGenre(genre: g.id),
    );
    addScoped(
      l10n.libraryTabLabel(LibraryTabId.folders),
      res.folders,
      (g) => TrackFilterDto.byFolder(dirPath: g.id),
    );

    return ListView(
      padding: EdgeInsets.fromLTRB(14, 0, 14, bottomPad),
      children: rows,
    );
  }

  Widget _searchSectionHeader(String left, String right) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(10, 14, 10, 4),
      child: Row(
        children: [
          Text(
            left,
            style: const TextStyle(
              fontSize: 12.5,
              fontWeight: FontWeight.w600,
              color: AgileUiColors.text,
            ),
          ),
          const Spacer(),
          Text(
            right,
            style: const TextStyle(fontSize: 11.5, color: AgileUiColors.textSub),
          ),
        ],
      ),
    );
  }

  Widget _buildContentSwitcher(
    LibraryTabId requestedTab,
    LibraryDrillDown? requestedDrill,
    WindChimeL10n l10n,
    Color accent,
    int? currentTrackId,
    double bottomPad,
  ) {
    final activeKey = _displayed != null
        ? ValueKey<String>(_displayed!.slotKey)
        : const ValueKey<String>('__agile_lib_initial__');
    final int slideDir = _contentSlideDir;
    final bool isDrill = _contentIsDrill;
    return ClipRect(
      child: AnimatedSwitcher(
        duration: AgileUiMotion.subPageDuration,
        reverseDuration: const Duration(milliseconds: 220),
        switchInCurve: Curves.linear,
        switchOutCurve: Curves.linear,
        transitionBuilder: (child, anim) {
          final isIncoming = child.key == activeKey;
          final beginOffset = isIncoming
              ? Offset(slideDir * (isDrill ? 0.16 : 0.10), 0)
              : Offset(-slideDir * (isDrill ? 0.08 : 0.06), 0);
          final beginScale = isIncoming ? (isDrill ? 0.96 : 0.985) : 0.96;
          final fade = CurvedAnimation(
            parent: anim,
            curve: Curves.easeOut,
            reverseCurve: Curves.easeIn,
          );
          final motion = CurvedAnimation(
            parent: anim,
            curve: AgileUiMotion.subPageCurve,
            reverseCurve: Curves.easeInCubic,
          );
          return FadeTransition(
            opacity: fade,
            child: SlideTransition(
              position: Tween<Offset>(
                begin: beginOffset,
                end: Offset.zero,
              ).animate(motion),
              child: ScaleTransition(
                scale: Tween<double>(begin: beginScale, end: 1.0).animate(motion),
                child: child,
              ),
            ),
          );
        },
        child: KeyedSubtree(
          key: activeKey,
          child: _buildContentBody(
            requestedTab,
            requestedDrill,
            l10n,
            accent,
            currentTrackId,
            bottomPad,
          ),
        ),
      ),
    );
  }

  Widget _buildContentBody(
    LibraryTabId requestedTab,
    LibraryDrillDown? requestedDrill,
    WindChimeL10n l10n,
    Color accent,
    int? currentTrackId,
    double bottomPad,
  ) {
    if (_error != null) {
      return Center(
        child: Text(
          l10n.libraryLoadFailed(_error!),
          style: const TextStyle(fontSize: 13, color: AgileUiColors.textSub),
        ),
      );
    }

    final snap = _displayed;
    if (snap == null) {
      return _loading
          ? const Center(child: CircularProgressIndicator(strokeWidth: 2))
          : const SizedBox.shrink();
    }

    // Strictly render from `snap.tab` & `snap.drill` so tab/data NEVER mismatch for 1 frame!
    final tab = snap.tab;
    final drill = snap.drill;
    final tracks = snap.tracks;
    final groups = snap.groups;
    final playlists = snap.playlists;
    final folderListing = snap.folderListing;
    final hasMoreTracks = snap.hasMoreTracks;

    // 1. Folders view
    if (tab == LibraryTabId.folders && drill?.groupId == null) {
      final listing = folderListing;
      if (listing == null ||
          (listing.folders.isEmpty &&
              listing.playlists.isEmpty &&
              tracks.isEmpty)) {
        return _emptyView(l10n.noTracksTitle, l10n.emptyGroupHint, l10n, false);
      }
      final folders = listing.folders;
      final pls = listing.playlists;
      final total = folders.length + pls.length + tracks.length;
      return _AgileLibrarySpringViewport(
        key: ValueKey<String>('vp_folders_${snap.slotKey}'),
        recordItemExtent: _songRowExtent,
        builder: (scrollCtrl, springCtrl) => ListView.builder(
          controller: scrollCtrl,
          physics: const BouncingScrollPhysics(
            parent: AlwaysScrollableScrollPhysics(),
          ),
          padding: EdgeInsets.fromLTRB(14, 4, 14, bottomPad),
          itemCount: total,
          itemBuilder: (context, index) {
            if (index < folders.length) {
              final f = folders[index];
              return AgileSpringListItem(
                index: index,
                itemExtent: _groupRowExtent,
                topOffset: 4.0,
                child: _AgileGroupRow(
                  icon: Icons.folder_outlined,
                  name: f.name,
                  sub: l10n.trackCountLabel(f.trackCount),
                  onTap: () {
                    WindChimeHaptics.tap();
                    ref
                        .read(shellNavigationProvider.notifier)
                        .pushFolderPath(f.path, f.name);
                  },
                ),
              );
            }
            final pIdx = index - folders.length;
            if (pIdx < pls.length) {
              final p = pls[pIdx];
              return AgileSpringListItem(
                index: index,
                itemExtent: _groupRowExtent,
                topOffset: 4.0,
                child: _AgileGroupRow(
                  icon: Icons.queue_music_rounded,
                  name: p.name,
                  sub: l10n.trackCountLabel(p.trackCount),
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
                ),
              );
            }
            final tIdx = pIdx - pls.length;
            final t = tracks[tIdx];
            void play() => unawaited(
              _playTrack(
                tab: tab,
                drill: drill,
                track: t,
                fallbackList: tracks,
                fallbackIndex: tIdx,
              ),
            );
            return AgileSpringListItem(
              index: index,
              itemExtent: _songRowExtent,
              topOffset: 4.0,
              child: _AgileSongRow(
                index: tIdx,
                track: t,
                isPlaying: currentTrackId == t.id,
                accent: accent,
                l10n: l10n,
                onTap: play,
                onTapInfo: () => _openSongSheet(t, tab, drill, play),
              ),
            );
          },
        ),
      );
    }

    // 2. Dual-zone Playlists view (every item sequentially participates in the spring chain!)
    if (tab == LibraryTabId.playlists && drill == null) {
      final internal = playlists
          .where((p) => p.kind == PlaylistKindDto.internal)
          .toList(growable: false);
      final external = playlists
          .where((p) => p.kind == PlaylistKindDto.external_)
          .toList(growable: false);
      int springIdx = 0;
      return _AgileLibrarySpringViewport(
        key: ValueKey<String>('vp_playlists_${snap.slotKey}'),
        recordItemExtent: _groupRowExtent,
        builder: (scrollCtrl, _) => ListView(
          controller: scrollCtrl,
          physics: const BouncingScrollPhysics(
            parent: AlwaysScrollableScrollPhysics(),
          ),
          padding: EdgeInsets.fromLTRB(14, 4, 14, bottomPad),
          children: [
            AgileSpringListItem(
              index: springIdx++,
              itemExtent: _groupRowExtent,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(6, 6, 6, 10),
                child: AgileSpringPress(
                  pressedScale: 0.96,
                  child: GestureDetector(
                    onTap: () => _openCreatePlaylistDialog(tab, drill),
                    child: Container(
                      height: 46,
                      decoration: BoxDecoration(
                        color: AgileUiColors.surface,
                        borderRadius: BorderRadius.circular(14),
                        border: Border.all(color: AgileUiColors.line),
                      ),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          const Icon(
                            Icons.add_rounded,
                            size: 19,
                            color: AgileUiColors.text,
                          ),
                          const SizedBox(width: 6),
                          Text(
                            l10n.createPlaylistBtn,
                            style: const TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.w600,
                              color: AgileUiColors.text,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
            if (internal.isEmpty && external.isEmpty)
              AgileSpringListItem(
                index: springIdx++,
                itemExtent: _groupRowExtent,
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 48),
                  child: Text(
                    l10n.noPlaylistsTitle,
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                      fontSize: 13,
                      color: AgileUiColors.textSub,
                    ),
                  ),
                ),
              ),
            if (internal.isNotEmpty) ...[
              AgileSpringListItem(
                index: springIdx++,
                itemExtent: 34.0,
                child: _sectionLabel(l10n.internalPlaylistsSection),
              ),
              for (int i = 0; i < internal.length; i++)
                AgileSpringListItem(
                  index: springIdx++,
                  itemExtent: _groupRowExtent,
                  child: _AgileGroupRow(
                    icon: Icons.queue_music_rounded,
                    iconColor: accent,
                    leadingOverride: WindChimePlaylistCoverCollage(
                      coverPaths: internal[i].coverPaths,
                      size: 46,
                      borderRadius: 12,
                      dividerColor: AgileUiColors.line,
                      fallback: ColoredBox(
                        color: AgileUiColors.surface,
                        child: Center(
                          child: Icon(
                            Icons.queue_music_rounded,
                            size: 22,
                            color: accent,
                          ),
                        ),
                      ),
                    ),
                    name: internal[i].name,
                    sub: l10n.trackCountLabel(internal[i].trackCount),
                    trailing: Semantics(
                      button: true,
                      label: l10n.playlistDetailSemantic,
                      child: AgileSpringPress(
                        pressedScale: 0.88,
                        child: Material(
                          type: MaterialType.transparency,
                          child: InkWell(
                            key: ValueKey<String>(
                              'agile_playlist_detail_${internal[i].id}',
                            ),
                            borderRadius: BorderRadius.circular(14),
                            splashColor: AgileUiColors.surfaceActive,
                            highlightColor: AgileUiColors.surface,
                            onTap: () {
                              WindChimeHaptics.tap();
                              _openPlaylistMenu(internal[i], tab, drill);
                            },
                            child: const SizedBox(
                              width: 48,
                              height: 58,
                              child: Center(
                                child: WindChimeIcon(
                                  WindChimeIconData.fourDots,
                                  size: 19,
                                  color: AgileUiColors.textSub,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                    onTap: () {
                      WindChimeHaptics.tap();
                      ref
                          .read(shellNavigationProvider.notifier)
                          .pushLibraryGroup(
                            LibraryTabId.playlists,
                            '${internal[i].id}',
                            internal[i].name,
                          );
                    },
                  ),
                ),
            ],
            if (external.isNotEmpty) ...[
              AgileSpringListItem(
                index: springIdx++,
                itemExtent: 34.0,
                child: _sectionLabel(l10n.externalPlaylistsSection),
              ),
              for (int i = 0; i < external.length; i++)
                AgileSpringListItem(
                  index: springIdx++,
                  itemExtent: _groupRowExtent,
                  child: _AgileGroupRow(
                    icon: Icons.playlist_play_rounded,
                    leadingOverride: WindChimePlaylistCoverCollage(
                      coverPaths: external[i].coverPaths,
                      size: 46,
                      borderRadius: 12,
                      dividerColor: AgileUiColors.line,
                      fallback: const ColoredBox(
                        color: AgileUiColors.surface,
                        child: Center(
                          child: Icon(
                            Icons.playlist_play_rounded,
                            size: 22,
                            color: AgileUiColors.textSub,
                          ),
                        ),
                      ),
                    ),
                    name: external[i].name,
                    sub: external[i].sourceLabel != null &&
                            external[i].sourceLabel!.isNotEmpty
                        ? '${l10n.playlistFromSource(external[i].sourceLabel!)} · ${l10n.trackCountLabel(external[i].trackCount)}'
                        : l10n.trackCountLabel(external[i].trackCount),
                    onTap: () {
                      WindChimeHaptics.tap();
                      ref
                          .read(shellNavigationProvider.notifier)
                          .pushLibraryGroup(
                            LibraryTabId.playlists,
                            '${external[i].id}',
                            external[i].name,
                          );
                    },
                  ),
                ),
            ],
          ],
        ),
      );
    }

    // 3. Group rows (Artist / Album / AlbumArtist / Genre)
    if (groups.isNotEmpty) {
      return _AgileLibrarySpringViewport(
        key: ValueKey<String>('vp_groups_${snap.slotKey}'),
        recordItemExtent: _groupRowExtent,
        builder: (scrollCtrl, _) => ListView.builder(
          controller: scrollCtrl,
          physics: const BouncingScrollPhysics(
            parent: AlwaysScrollableScrollPhysics(),
          ),
          padding: EdgeInsets.fromLTRB(14, 4, 14, bottomPad),
          itemExtent: _groupRowExtent,
          itemCount: groups.length,
          itemBuilder: (context, index) {
            final g = groups[index];
            final title = l10n.localizeGroupTitle(tab, g.title);
            return AgileSpringListItem(
              index: index,
              itemExtent: _groupRowExtent,
              topOffset: 4.0,
              child: _AgileGroupRow(
                icon: _groupIconFor(tab),
                name: title,
                sub:
                    '${l10n.libraryTabLabel(tab)} · ${l10n.trackCountLabel(g.trackCount)}',
                onTap: () {
                  WindChimeHaptics.tap();
                  ref
                      .read(shellNavigationProvider.notifier)
                      .pushLibraryGroup(tab, g.id, title);
                },
              ),
            );
          },
        ),
      );
    }

    // 4. Flat or drilled-down tracks list
    if (tracks.isEmpty) {
      return _emptyView(
        tab == LibraryTabId.favorites
            ? l10n.noFavoritesTitle
            : l10n.noTracksTitle,
        tab == LibraryTabId.favorites
            ? l10n.noFavoritesHint
            : (drill != null ? l10n.emptyGroupHint : l10n.noTracksHint),
        l10n,
        tab == LibraryTabId.all && drill == null,
      );
    }

    return _AgileLibrarySpringViewport(
      key: ValueKey<String>('vp_tracks_${snap.slotKey}'),
      recordItemExtent: _songRowExtent,
      onNearBottom: () {
        if (hasMoreTracks && !_loading) {
          unawaited(_loadView(tab: tab, drill: drill, append: true));
        }
      },
      builder: (scrollCtrl, _) => ListView.builder(
        controller: scrollCtrl,
        physics: const BouncingScrollPhysics(
          parent: AlwaysScrollableScrollPhysics(),
        ),
        padding: EdgeInsets.fromLTRB(14, 4, 14, bottomPad),
        itemExtent: _songRowExtent,
        itemCount: tracks.length,
        itemBuilder: (context, index) {
          final t = tracks[index];
          void play() => unawaited(
            _playTrack(
              tab: tab,
              drill: drill,
              track: t,
              fallbackList: tracks,
              fallbackIndex: index,
            ),
          );
          return AgileSpringListItem(
            index: index,
            itemExtent: _songRowExtent,
            topOffset: 4.0,
            child: _AgileSongRow(
              index: index,
              track: t,
              isPlaying: currentTrackId == t.id,
              accent: accent,
              l10n: l10n,
              onTap: play,
              onTapInfo: () => _openSongSheet(t, tab, drill, play),
            ),
          );
        },
      ),
    );
  }

  Widget _sectionLabel(String label) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(10, 12, 10, 4),
      child: Text(
        label,
        style: const TextStyle(
          fontSize: 12,
          fontWeight: FontWeight.w600,
          color: AgileUiColors.textSub,
        ),
      ),
    );
  }

  Widget _emptyView(
    String title,
    String hint,
    WindChimeL10n l10n,
    bool showFolderAction,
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
                fontSize: 15,
                fontWeight: FontWeight.w600,
                color: AgileUiColors.text,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              hint,
              textAlign: TextAlign.center,
              style: const TextStyle(
                fontSize: 13,
                color: AgileUiColors.textSub,
              ),
            ),
            if (showFolderAction) ...[
              const SizedBox(height: 16),
              AgileSpringPress(
                pressedScale: 0.94,
                child: GestureDetector(
                  onTap: widget.onOpenSettingsFolders,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 18,
                      vertical: 11,
                    ),
                    decoration: BoxDecoration(
                      color: AgileUiColors.text,
                      borderRadius: BorderRadius.circular(14),
                    ),
                    child: Text(
                      l10n.goToAddFolders,
                      style: const TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w600,
                        color: Color(0xFF000000),
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// Owns an isolated [ScrollController] + [AgileSpringScrollController] per Library
/// view so `AnimatedSwitcher` can cross-animate outgoing and incoming lists smoothly
/// with zero `ScrollController attached to multiple scroll views` exceptions.
class _AgileLibrarySpringViewport extends StatefulWidget {
  const _AgileLibrarySpringViewport({
    super.key,
    required this.recordItemExtent,
    required this.builder,
    this.onNearBottom,
  });

  final double recordItemExtent;
  final Widget Function(
    ScrollController scrollController,
    AgileSpringScrollController springController,
  ) builder;
  final VoidCallback? onNearBottom;

  @override
  State<_AgileLibrarySpringViewport> createState() =>
      _AgileLibrarySpringViewportState();
}

class _AgileLibrarySpringViewportState
    extends State<_AgileLibrarySpringViewport>
    with TickerProviderStateMixin {
  late final ScrollController _scrollController;
  late final AgileSpringScrollController _springController;

  @override
  void initState() {
    super.initState();
    _scrollController = ScrollController();
    _springController = AgileSpringScrollController(
      vsync: this,
      scrollController: _scrollController,
      defaultItemExtent: widget.recordItemExtent,
    );
  }

  @override
  void didUpdateWidget(covariant _AgileLibrarySpringViewport oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.recordItemExtent != widget.recordItemExtent) {
      _springController.updateItemExtent(widget.recordItemExtent);
    }
  }

  @override
  void dispose() {
    _springController.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // Do NOT override per-row `AgileSpringListItem` exact anchor indices with a
    // crude outer `localY / itemExtent` estimate; let each item report its true index.
    return NotificationListener<ScrollNotification>(
      onNotification: (n) {
        _springController.handleNotification(n);
        final cb = widget.onNearBottom;
        if (cb != null &&
            n.metrics.pixels >= n.metrics.maxScrollExtent - 320) {
          cb();
        }
        return false;
      },
      child: AgileSpringScrollScope(
        controller: _springController,
        child: widget.builder(_scrollController, _springController),
      ),
    );
  }
}

class _AgileLibViewSnapshot {
  const _AgileLibViewSnapshot({
    required this.slotKey,
    required this.tab,
    required this.drill,
    this.tracks = const [],
    this.groups = const [],
    this.playlists = const [],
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

class _AgileGroupRow extends StatelessWidget {
  const _AgileGroupRow({
    required this.icon,
    required this.name,
    required this.sub,
    required this.onTap,
    this.iconColor = AgileUiColors.textSub,
    this.leadingOverride,
    this.trailing,
  });

  final IconData icon;
  final Color iconColor;
  final Widget? leadingOverride;
  final String name;
  final String sub;
  final VoidCallback onTap;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    // Decouple trailing button outside the row's InkWell so taps on the 4-dot
    // playlist detail button NEVER get intercepted by row navigation (`灵动 #2`).
    return SizedBox(
      height: 66,
      child: Row(
        children: [
          Expanded(
            child: AgileSpringPress(
              pressedScale: 0.97,
              child: InkWell(
                borderRadius: BorderRadius.circular(14),
                splashColor: AgileUiColors.surface,
                highlightColor: AgileUiColors.surface,
                onTap: onTap,
                child: Padding(
                  padding: EdgeInsets.only(
                    left: 10,
                    right: trailing != null ? 4 : 10,
                  ),
                  child: Row(
                    children: [
                      leadingOverride ??
                          Container(
                            width: 46,
                            height: 46,
                            decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(12),
                              color: AgileUiColors.surface,
                            ),
                            alignment: Alignment.center,
                            child: Icon(icon, size: 22, color: iconColor),
                          ),
                      const SizedBox(width: 14),
                      Expanded(
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontSize: 15,
                                fontWeight: FontWeight.w500,
                                color: AgileUiColors.text,
                              ),
                            ),
                            const SizedBox(height: 4),
                            Text(
                              sub,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontSize: 12,
                                color: AgileUiColors.textSub,
                              ),
                            ),
                          ],
                        ),
                      ),
                      if (trailing == null)
                        const Icon(
                          Icons.chevron_right_rounded,
                          size: 18,
                          color: AgileUiColors.textSub,
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ),
          ?trailing,
        ],
      ),
    );
  }
}

class _AgileSongRow extends StatelessWidget {
  const _AgileSongRow({
    required this.index,
    required this.track,
    required this.isPlaying,
    required this.accent,
    required this.l10n,
    required this.onTap,
    required this.onTapInfo,
  });

  final int index;
  final TrackSummaryDto track;
  final bool isPlaying;
  final Color accent;
  final WindChimeL10n l10n;
  final VoidCallback onTap;
  final VoidCallback onTapInfo;

  @override
  Widget build(BuildContext context) {
    // Decouple info button outside the row's InkWell so tapping details never starts playback.
    return SizedBox(
      height: 62,
      child: Row(
        children: [
          Expanded(
            child: AgileSpringPress(
              pressedScale: 0.97,
              child: InkWell(
                borderRadius: BorderRadius.circular(14),
                splashColor: AgileUiColors.surface,
                highlightColor: AgileUiColors.surface,
                onTap: onTap,
                child: Padding(
                  padding: const EdgeInsets.only(left: 10, right: 4),
                  child: Row(
                    children: [
                      SizedBox(
                        width: 24,
                        child: Text(
                          '${index + 1}',
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            fontSize: 12,
                            color: isPlaying ? accent : AgileUiColors.textSub,
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                        ),
                      ),
                      const SizedBox(width: 14),
                      Expanded(
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              track.title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 15,
                                fontWeight: FontWeight.w500,
                                color: isPlaying ? accent : AgileUiColors.text,
                              ),
                            ),
                            const SizedBox(height: 4),
                            Text(
                              l10n.localizeArtist(track.artistDisplay),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontSize: 12,
                                color: AgileUiColors.textSub,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
          AgileIconButton(
            size: 46,
            iconSize: 19,
            color: AgileUiColors.textSub,
            icon: Icons.info_outline_rounded,
            semanticLabel: l10n.trackDetailsLabel,
            onTap: onTapInfo,
          ),
        ],
      ),
    );
  }
}

/// Exact `angle_ui` `#song_sheet` bottom sheet (`#141414`, rounded-top-24):
/// `72×72` cover + title/artist + full key/value metadata rows + white `立即播放` button + quick actions.
class _AgileSongInfoSheet extends ConsumerStatefulWidget {
  const _AgileSongInfoSheet({
    required this.trackId,
    required this.onPlayNow,
    required this.onMutated,
  });

  final int trackId;
  final VoidCallback onPlayNow;
  final VoidCallback onMutated;

  @override
  ConsumerState<_AgileSongInfoSheet> createState() =>
      _AgileSongInfoSheetState();
}

class _AgileSongInfoSheetState extends ConsumerState<_AgileSongInfoSheet> {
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

  @override
  Widget build(BuildContext context) {
    final l10n = ref.watch(windChimeL10nProvider);
    if (_loading) {
      return const SafeArea(
        child: SizedBox(
          height: 200,
          child: Center(child: CircularProgressIndicator(strokeWidth: 2)),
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

    final specs = formatAudioSpecLines(
      sampleRateHz: d.sampleRateHz,
      bitDepth: d.bitDepth,
      bitrateBps: d.bitrateBps,
      badge: d.qualityBadge,
    );

    Widget metaRow(String k, String v) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 5),
        child: Row(
          children: [
            Text(
              k,
              style: const TextStyle(
                fontSize: 13,
                color: AgileUiColors.textSub,
              ),
            ),
            const SizedBox(width: 16),
            Expanded(
              child: Text(
                v.isEmpty ? '-' : v,
                textAlign: TextAlign.right,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 13, color: AgileUiColors.text),
              ),
            ),
          ],
        ),
      );
    }

    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * 0.82,
        ),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 10, 20, 18),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      l10n.trackDetailsLabel,
                      style: const TextStyle(
                        fontSize: 17,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  AgileIconButton(
                    size: 36,
                    iconSize: 20,
                    icon: Icons.close_rounded,
                    onTap: () => Navigator.of(context).pop(),
                  ),
                ],
              ),
              Flexible(
                child: SingleChildScrollView(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 10),
                        child: Row(
                          children: [
                            AgileCoverBox(
                              coverPath: d.mediumCoverPath ?? d.thumbCoverPath,
                              size: 72,
                              borderRadius: 14,
                              cacheWidth: 160,
                              placeholderIconSize: 28,
                            ),
                            const SizedBox(width: 16),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    d.title,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                      fontSize: 17,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                  const SizedBox(height: 6),
                                  Text(
                                    l10n.localizeArtist(d.artistDisplay),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                      fontSize: 12,
                                      color: AgileUiColors.textSub,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                      const Divider(color: AgileUiColors.line),
                      metaRow(l10n.metaArtist, l10n.localizeArtist(d.artistDisplay)),
                      metaRow(l10n.metaAlbum, l10n.localizeAlbum(d.albumName)),
                      metaRow(
                        l10n.metaAlbumArtist,
                        l10n.localizeAlbumArtist(d.albumArtist),
                      ),
                      metaRow(l10n.metaGenre, l10n.localizeGenre(d.genre)),
                      metaRow(l10n.metaFileName, d.fileName),
                      metaRow(
                        l10n.metaFormat,
                        (d.codec.isNotEmpty ? d.codec : d.format.name)
                            .toUpperCase(),
                      ),
                      metaRow(l10n.metaChannels, '${d.channels}'),
                      metaRow(l10n.metaSampleRate, specs.line1),
                      metaRow(l10n.metaBitDepth, specs.line2),
                      metaRow(l10n.metaBitrate, specs.line3),
                      metaRow(
                        l10n.metaDuration,
                        formatDurationMs(d.durationMs.toInt()),
                      ),
                      const SizedBox(height: 12),
                      // Primary white `.sheet_button`: 立即播放
                      AgileSpringPress(
                        pressedScale: 0.95,
                        child: GestureDetector(
                          onTap: () {
                            Navigator.of(context).pop();
                            widget.onPlayNow();
                          },
                          child: Container(
                            height: 48,
                            decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(14),
                              color: AgileUiColors.text,
                            ),
                            alignment: Alignment.center,
                            child: Text(
                              l10n.isEn ? 'Play Now' : '立即播放',
                              style: const TextStyle(
                                fontSize: 15,
                                fontWeight: FontWeight.w600,
                                color: Color(0xFF000000),
                              ),
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(height: 10),
                      Row(
                        children: [
                          Expanded(
                            child: _subAction(
                              l10n.actionPlayNext,
                              () async {
                                await rust_pb.insertPlayNext(trackId: d.id);
                                if (context.mounted) Navigator.of(context).pop();
                                ref
                                    .read(toastProvider.notifier)
                                    .show(l10n.insertedPlayNextToast);
                              },
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: _subAction(
                              l10n.actionAppendToQueue,
                              () async {
                                await rust_pb.appendToQueue(trackId: d.id);
                                if (context.mounted) Navigator.of(context).pop();
                                ref
                                    .read(toastProvider.notifier)
                                    .show(l10n.appendedToQueueToast);
                              },
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      Row(
                        children: [
                          Expanded(
                            child: _subAction(
                              l10n.actionShareTrack,
                              () async {
                                final paths = await rust_lib.getTrackSharePaths(
                                  trackId: d.id,
                                );
                                if (context.mounted) Navigator.of(context).pop();
                                if (paths.isNotEmpty) {
                                  await WindChimePlatformBridge.instance
                                      .shareFiles(paths);
                                }
                              },
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: _subAction(
                              l10n.actionDeleteTrack,
                              () async {
                                final ok = await showDialog<bool>(
                                  context: context,
                                  builder: (ctx) => AlertDialog(
                                    title: Text(l10n.confirmDeleteTrackTitle),
                                    content: Text(
                                      l10n.confirmDeleteTrackMessage(d.title),
                                    ),
                                    actions: [
                                      TextButton(
                                        onPressed: () =>
                                            Navigator.of(ctx).pop(false),
                                        child: Text(l10n.cancel),
                                      ),
                                      FilledButton(
                                        style: FilledButton.styleFrom(
                                          backgroundColor:
                                              AgileUiColors.dangerText,
                                          foregroundColor: Colors.white,
                                        ),
                                        onPressed: () =>
                                            Navigator.of(ctx).pop(true),
                                        child: Text(
                                          l10n.confirmDeleteTrackAction,
                                        ),
                                      ),
                                    ],
                                  ),
                                );
                                if (ok != true) return;
                                final rep = await rust_lib.deleteTrackFiles(
                                  trackId: d.id,
                                );
                                if (context.mounted) Navigator.of(context).pop();
                                ref
                                    .read(toastProvider.notifier)
                                    .show(
                                      l10n.trackDeletedToast(
                                        rep.deletedLrcPath != null,
                                      ),
                                    );
                                widget.onMutated();
                              },
                              danger: true,
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _subAction(
    String label,
    VoidCallback onTap, {
    bool danger = false,
  }) {
    return AgileSpringPress(
      pressedScale: 0.95,
      child: GestureDetector(
        onTap: () {
          WindChimeHaptics.tap();
          onTap();
        },
        child: Container(
          height: 42,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(12),
            color: danger ? AgileUiColors.dangerBg : AgileUiColors.surface,
          ),
          alignment: Alignment.center,
          child: Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w500,
              color: danger ? AgileUiColors.dangerText : AgileUiColors.text,
            ),
          ),
        ),
      ),
    );
  }
}
