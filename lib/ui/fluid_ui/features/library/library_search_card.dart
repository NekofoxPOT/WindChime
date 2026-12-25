import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:windchime/core/l10n/windchime_l10n.dart';
import 'package:windchime/core/platform/windchime_haptics.dart';
import 'package:windchime/core/state/navigation_state.dart';
import 'package:windchime/core/state/windchime_state.dart';
import 'package:windchime/src/rust/api/commands/library.dart' as rust_lib;
import 'package:windchime/src/rust/api/commands/playback.dart' as rust_pb;
import 'package:windchime/src/rust/api/dto.dart';
import 'package:windchime/ui/fluid_ui/features/library/track_detail_modal.dart';
import 'package:windchime/ui/fluid_ui/theme/windchime_glass_theme.dart';
import 'package:windchime/ui/fluid_ui/theme/windchime_motion.dart';
import 'package:windchime/ui/fluid_ui/widgets/ambient_cover_backdrop.dart';
import 'package:windchime/ui/fluid_ui/widgets/feather_mask.dart';
import 'package:windchime/ui/fluid_ui/widgets/glass_container.dart';
import 'package:windchime/ui/fluid_ui/widgets/glass_scrollbar.dart';
import 'package:windchime/ui/fluid_ui/widgets/tactile_glass_button.dart';
import 'package:windchime/ui/fluid_ui/widgets/windchime_icons.dart';

/// Dedicated Page-0 ("负一屏") Live Categorized Search Card (W35 #5).
///
/// Strictly independent of user category tab ordering (`visibleTabs`). Displays grouped
/// matches with top-right source classification badges (`来自 所有歌曲`, `来自 播放列表`,
/// `来自 专辑`, etc.) so playing from any match defines an accurate queue boundary.
class WindChimeLibrarySearchCard extends ConsumerStatefulWidget {
  const WindChimeLibrarySearchCard({
    super.key,
    @visibleForTesting this.initialResultForTest,
  });

  final GroupedSearchResultDto? initialResultForTest;

  @override
  ConsumerState<WindChimeLibrarySearchCard> createState() =>
      _WindChimeLibrarySearchCardState();
}

class _WindChimeLibrarySearchCardState
    extends ConsumerState<WindChimeLibrarySearchCard>
    with AutomaticKeepAliveClientMixin {
  final ScrollController _scrollController = ScrollController();
  Timer? _debounceTimer;
  int _requestSeq = 0;
  bool _loading = false;
  String _lastQuery = '';
  GroupedSearchResultDto? _result;

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    if (widget.initialResultForTest != null) {
      _result = widget.initialResultForTest;
      _lastQuery = widget.initialResultForTest!.query;
    }
  }

  @override
  void dispose() {
    _debounceTimer?.cancel();
    _scrollController.dispose();
    super.dispose();
  }

  void _scheduleSearch(String query) {
    final trimmed = query.trim();
    if (trimmed == _lastQuery && widget.initialResultForTest == null) return;
    _lastQuery = trimmed;
    _debounceTimer?.cancel();

    if (trimmed.isEmpty) {
      _requestSeq++;
      if (widget.initialResultForTest == null) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && _lastQuery.isEmpty) {
            setState(() {
              _loading = false;
              _result = null;
            });
          }
        });
      }
      return;
    }

    if (widget.initialResultForTest != null) return;
    _debounceTimer = Timer(const Duration(milliseconds: 120), () {
      unawaited(_executeSearch(trimmed));
    });
  }

  Future<void> _executeSearch(String query) async {
    if (!ref.read(engineBootstrapProvider).ready) return;
    final seq = ++_requestSeq;
    if (mounted) setState(() => _loading = true);
    try {
      final res = await rust_lib.searchLibraryGrouped(
        query: query,
        limitPerGroup: 30,
      );
      if (!mounted || seq != _requestSeq) return;
      setState(() {
        _result = res;
        _loading = false;
      });
    } catch (_) {
      if (!mounted || seq != _requestSeq) return;
      setState(() {
        _result = null;
        _loading = false;
      });
    }
  }

  Future<void> _playFromAllSongs(
    TrackSummaryDto track, {
    TrackFilterDto filter = const TrackFilterDto.all(),
  }) async {
    WindChimeHaptics.tap();
    try {
      await rust_pb.setQueueFromFilter(
        filter: filter,
        startTrackId: track.id,
      );
    } catch (_) {
      // Safe no-op in widget tests without live Rust runtime
    }
  }

  Future<void> _openOrPlayGroup({
    required LibraryTabId tab,
    required SearchGroupMatchDto match,
    required TrackFilterDto filter,
  }) async {
    WindChimeHaptics.tap();
    final firstId = match.firstTrackId;
    if (firstId != null) {
      try {
        await rust_pb.setQueueFromFilter(
          filter: filter,
          startTrackId: firstId,
        );
        return;
      } catch (_) {
        // Fallback to drilling in when live runtime is unavailable
      }
    }
    final nav = ref.read(shellNavigationProvider.notifier);
    nav.selectLibraryTab(tab);
    if (tab == LibraryTabId.folders) {
      nav.pushFolderPath(match.id, match.title);
    } else {
      nav.pushLibraryGroup(tab, match.id, match.title);
    }
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final query = ref.watch(
      shellNavigationProvider.select((s) => s.librarySearchQuery),
    );
    final detailTrackId = ref.watch(
      shellNavigationProvider.select(
        (s) => s.activeModal == ActiveModalKind.trackDetail &&
                s.librarySearchOpen
            ? s.detailTrackId
            : null,
      ),
    );
    final glass = WindChimeGlassTheme.of(context);
    final l10n = ref.watch(windChimeL10nProvider);

    if (widget.initialResultForTest == null) {
      _scheduleSearch(query);
    }

    return RepaintBoundary(
      child: WindChimeGlassContainer(
        borderRadius: BorderRadius.circular(25),
        child: Stack(
          fit: StackFit.expand,
          children: [
            _buildBody(
              effectiveQuery: widget.initialResultForTest != null
                  ? widget.initialResultForTest!.query
                  : query.trim(),
              glass: glass,
              l10n: l10n,
            ),
            WindChimeTrackDetailCardOverlay(
              trackId: detailTrackId,
              onClose: () =>
                  ref.read(shellNavigationProvider.notifier).closeModal(),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildBody({
    required String effectiveQuery,
    required WindChimeGlassTheme glass,
    required WindChimeL10n l10n,
  }) {
    if (effectiveQuery.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 28),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              WindChimeIcon(
                WindChimeIconData.search,
                size: 28,
                color: glass.foregroundMutedColor,
              ),
              const SizedBox(height: 12),
              Text(
                l10n.searchEmptyPromptTitle,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w600,
                  color: glass.foregroundStrongColor,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                l10n.searchEmptyPromptHint,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 12.5,
                  height: 1.5,
                  color: glass.foregroundMutedColor,
                ),
              ),
            ],
          ),
        ),
      );
    }

    if (_loading && _result == null) {
      return Center(child: CircularProgressIndicator(color: glass.accentColor));
    }

    final res = _result;
    final bool hasAny = res != null &&
        (res.tracks.isNotEmpty ||
            res.playlists.isNotEmpty ||
            res.albums.isNotEmpty ||
            res.artists.isNotEmpty ||
            res.genres.isNotEmpty ||
            res.folders.isNotEmpty);

    if (!hasAny) {
      return Center(
        child: Text(
          l10n.searchNoResults,
          style: TextStyle(fontSize: 14, color: glass.foregroundMutedColor),
        ),
      );
    }

    final slivers = <Widget>[const SliverToBoxAdapter(child: SizedBox(height: 12))];
    final configuredTabs = ref.watch(uiPrefsProvider.select((s) => s.tabs));

    void addGroupSection({
      required List<SearchGroupMatchDto> items,
      required String title,
      required String sectionSource,
      required String scopeWord,
      required LibraryTabId tab,
      required IconData icon,
      required TrackFilterDto Function(SearchGroupMatchDto) filterBuilder,
    }) {
      if (items.isEmpty) return;
      slivers.add(
        SliverToBoxAdapter(
          child: _sectionHeader(
            title: title,
            sourceBadge: sectionSource,
            glass: glass,
          ),
        ),
      );
      slivers.add(
        SliverList.builder(
          itemCount: items.length,
          itemBuilder: (context, index) {
            final item = items[index];
            return _buildGroupRow(
              item: item,
              scopeBadge: l10n.searchFromNamedScope(scopeWord, item.title),
              icon: icon,
              glass: glass,
              l10n: l10n,
              onTap: () => unawaited(
                _openOrPlayGroup(
                  tab: tab,
                  match: item,
                  filter: filterBuilder(item),
                ),
              ),
            );
          },
        ),
      );
    }

    void addTrackSliceSection({
      required List<TrackSummaryDto> items,
      required String title,
      required String sourceBadge,
      required TrackFilterDto filter,
    }) {
      if (items.isEmpty) return;
      slivers.add(
        SliverToBoxAdapter(
          child: _sectionHeader(
            title: title,
            sourceBadge: sourceBadge,
            glass: glass,
          ),
        ),
      );
      slivers.add(
        SliverList.builder(
          itemCount: items.length,
          itemBuilder: (context, index) => _buildTrackRow(
            items[index],
            glass,
            l10n,
            filter: filter,
          ),
        ),
      );
    }

    // W40 #8: Order search sections strictly by the user's `列表选项` tab order!
    final emitted = <LibraryTabId>{};
    final orderedTabs = <LibraryTabId>[
      for (final entry in configuredTabs)
        if (entry.enabled) entry.id,
      for (final fallback in LibraryTabId.values)
        if (fallback != LibraryTabId.externalTracks) fallback,
    ];
    for (final tab in orderedTabs) {
      if (!emitted.add(tab)) continue;
      switch (tab) {
        case LibraryTabId.all:
          addTrackSliceSection(
            items: res.tracks,
            title: l10n.searchSectionTracks,
            sourceBadge: l10n.searchFromAllSongs,
            filter: const TrackFilterDto.all(),
          );
          break;
        case LibraryTabId.favorites:
          addTrackSliceSection(
            items: res.tracks.where((t) => t.isFavorite).toList(growable: false),
            title: l10n.libraryTabLabel(LibraryTabId.favorites),
            sourceBadge: l10n.searchFromNamedScope(
              l10n.libraryTabLabel(LibraryTabId.favorites),
              effectiveQuery,
            ),
            filter: const TrackFilterDto.favorites(),
          );
          break;
        case LibraryTabId.hiRes:
          addTrackSliceSection(
            items: res.tracks
                .where((t) => t.qualityBadge == QualityBadgeDto.hiRes)
                .toList(growable: false),
            title: l10n.libraryTabLabel(LibraryTabId.hiRes),
            sourceBadge: l10n.searchFromNamedScope('Hi-Res', effectiveQuery),
            filter: const TrackFilterDto.hiRes(),
          );
          break;
        case LibraryTabId.dsd:
          addTrackSliceSection(
            items: res.tracks
                .where((t) => t.qualityBadge == QualityBadgeDto.dsd)
                .toList(growable: false),
            title: l10n.libraryTabLabel(LibraryTabId.dsd),
            sourceBadge: l10n.searchFromNamedScope('DSD', effectiveQuery),
            filter: const TrackFilterDto.dsd(),
          );
          break;
        case LibraryTabId.playlists:
          addGroupSection(
            items: res.playlists,
            title: l10n.libraryTabLabel(LibraryTabId.playlists),
            sectionSource: l10n.searchFromPlaylist,
            scopeWord: l10n.libraryTabLabel(LibraryTabId.playlists),
            tab: LibraryTabId.playlists,
            icon: Icons.queue_music_rounded,
            filterBuilder: (m) => TrackFilterDto.byPlaylist(
              playlistId: int.tryParse(m.id) ?? 0,
            ),
          );
          break;
        case LibraryTabId.albums:
          addGroupSection(
            items: res.albums,
            title: l10n.libraryTabLabel(LibraryTabId.albums),
            sectionSource: l10n.searchFromAlbum,
            scopeWord: l10n.libraryTabLabel(LibraryTabId.albums),
            tab: LibraryTabId.albums,
            icon: Icons.album_rounded,
            filterBuilder: (m) => TrackFilterDto.byAlbum(albumName: m.id),
          );
          break;
        case LibraryTabId.artists:
          addGroupSection(
            items: res.artists,
            title: l10n.libraryTabLabel(LibraryTabId.artists),
            sectionSource: l10n.searchFromArtist,
            scopeWord: l10n.libraryTabLabel(LibraryTabId.artists),
            tab: LibraryTabId.artists,
            icon: Icons.person_rounded,
            filterBuilder: (m) => TrackFilterDto.byArtist(
              artistId: int.tryParse(m.id) ?? 0,
            ),
          );
          break;
        case LibraryTabId.albumArtists:
          addGroupSection(
            items: res.albumArtists,
            title: l10n.libraryTabLabel(LibraryTabId.albumArtists),
            sectionSource: l10n.searchFromNamedScope(
              l10n.libraryTabLabel(LibraryTabId.albumArtists),
              effectiveQuery,
            ),
            scopeWord: l10n.libraryTabLabel(LibraryTabId.albumArtists),
            tab: LibraryTabId.albumArtists,
            icon: Icons.badge_outlined,
            filterBuilder: (m) =>
                TrackFilterDto.byAlbumArtist(albumArtist: m.id),
          );
          break;
        case LibraryTabId.genres:
          addGroupSection(
            items: res.genres,
            title: l10n.libraryTabLabel(LibraryTabId.genres),
            sectionSource: l10n.searchFromGenre,
            scopeWord: l10n.libraryTabLabel(LibraryTabId.genres),
            tab: LibraryTabId.genres,
            icon: Icons.music_note_rounded,
            filterBuilder: (m) => TrackFilterDto.byGenre(genre: m.id),
          );
          break;
        case LibraryTabId.folders:
          addGroupSection(
            items: res.folders,
            title: l10n.libraryTabLabel(LibraryTabId.folders),
            sectionSource: l10n.searchFromFolder,
            scopeWord: l10n.libraryTabLabel(LibraryTabId.folders),
            tab: LibraryTabId.folders,
            icon: Icons.folder_rounded,
            filterBuilder: (m) => TrackFilterDto.byFolder(dirPath: m.id),
          );
          break;
        case LibraryTabId.externalTracks:
          break;
      }
    }

    slivers.add(const SliverToBoxAdapter(child: SizedBox(height: 18)));

    return WindChimeGlassScrollbar(
      controller: _scrollController,
      rightInset: 4.0,
      topInset: 14,
      bottomInset: 18,
      thumbWidth: 10.0,
      hitWidth: 20.0,
      minThumbHeight: 48,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14),
        child: WindChimeFeatherMask(
          preset: WindChimeFeatherPreset.vertical25,
          child: CustomScrollView(
            controller: _scrollController,
            physics: const BouncingScrollPhysics(
              parent: AlwaysScrollableScrollPhysics(),
            ),
            slivers: slivers,
          ),
        ),
      ),
    );
  }

  Widget _sectionHeader({
    required String title,
    required String sourceBadge,
    required WindChimeGlassTheme glass,
  }) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(6, 10, 6, 6),
      child: Row(
        children: [
          Text(
            title,
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w700,
              color: glass.foregroundStrongColor,
            ),
          ),
          const Spacer(),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(10),
              color: glass.activeChipSurfaceColor,
            ),
            child: Text(
              sourceBadge,
              style: TextStyle(
                fontSize: 10,
                fontWeight: FontWeight.w600,
                color: glass.foregroundMutedColor,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildTrackRow(
    TrackSummaryDto track,
    WindChimeGlassTheme glass,
    WindChimeL10n l10n, {
    TrackFilterDto filter = const TrackFilterDto.all(),
  }) {
    final specs = formatAudioSpecLines(
      sampleRateHz: track.sampleRateHz,
      bitDepth: track.bitDepth,
      bitrateBps: track.bitrateBps,
      badge: track.qualityBadge,
    );
    return SizedBox(
      height: 60,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(14),
          onTap: () => unawaited(_playFromAllSongs(track, filter: filter)),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 6),
            child: Row(
              children: [
                WindChimeCoverImage(
                  coverPath: track.thumbCoverPath,
                  size: 36,
                  borderRadius: BorderRadius.circular(8),
                  cacheDimension: 96,
                ),
                const SizedBox(width: 11),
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
                          fontSize: 13.5,
                          fontWeight: FontWeight.w700,
                          color: glass.foregroundStrongColor,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        '${l10n.localizeArtist(track.artistDisplay)} · ${specs.line1}',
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
                WindChimeTactileButton(
                  useGlassContainer: true,
                  width: 30,
                  height: 30,
                  minTouchSize: 34,
                  circularHitTest: true,
                  borderRadius: BorderRadius.circular(15),
                  pressedScale: WindChimeMotion.scaleButtonPress,
                  semanticLabel: l10n.trackDetailsLabel,
                  onTap: () {
                    WindChimeHaptics.tap();
                    ref
                        .read(shellNavigationProvider.notifier)
                        .openTrackDetail(track.id);
                  },
                  builder: (_, fg, _) => Icon(
                    Icons.more_horiz_rounded,
                    size: 16,
                    color: fg,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildGroupRow({
    required SearchGroupMatchDto item,
    required String scopeBadge,
    required IconData icon,
    required WindChimeGlassTheme glass,
    required WindChimeL10n l10n,
    required VoidCallback onTap,
  }) {
    return SizedBox(
      height: 54,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(14),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 6),
            child: Row(
              children: [
                if (item.thumbCoverPath != null &&
                    item.thumbCoverPath!.isNotEmpty)
                  WindChimeCoverImage(
                    coverPath: item.thumbCoverPath,
                    size: 30,
                    borderRadius: BorderRadius.circular(15),
                    cacheDimension: 96,
                  )
                else
                  Container(
                    width: 30,
                    height: 30,
                    decoration: BoxDecoration(
                      color: glass.isLightCover
                          ? const Color.fromRGBO(115, 115, 120, 0.85)
                          : const Color.fromRGBO(255, 255, 255, 0.25),
                      shape: BoxShape.circle,
                    ),
                    alignment: Alignment.center,
                    child: Icon(
                      icon,
                      size: 15,
                      color: Colors.white.withValues(alpha: 0.92),
                    ),
                  ),
                const SizedBox(width: 11),
                Expanded(
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        item.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 13.5,
                          fontWeight: FontWeight.w700,
                          color: glass.foregroundStrongColor,
                        ),
                      ),
                      Text(
                        l10n.trackCountLabel(item.trackCount),
                        style: TextStyle(
                          fontSize: 11,
                          color: glass.foregroundMutedColor,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 6),
                ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 118),
                  child: Text(
                    scopeBadge,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    textAlign: TextAlign.right,
                    style: TextStyle(
                      fontSize: 10,
                      fontWeight: FontWeight.w600,
                      color: glass.foregroundMutedColor,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
