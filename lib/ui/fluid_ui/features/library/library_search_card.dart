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

/// Dedicated Page-0 ("负一屏") Live Categorized Search Card (W35 #5 / W40 #8 / W42):
///
/// Orders matched scopes strictly by the user's `列表选项` (`uiPrefsProvider.tabs`).
/// Each matched scope displays:
/// - Top-left: category mode name (e.g. `所有歌曲`, `播放列表`, `专辑`, `歌手`, `文件夹`)
/// - Top-right: exact source badge (`来自 所有歌曲`, `来自 0.总歌单`, `来自 十一月的萧邦`, etc.)
/// - Rows below: the actual matching songs (tapping plays with that scope's queue boundary;
///   tapping the isolated `30×30` 3-dot button ONLY opens Track Detail and NEVER triggers play!).
class WindChimeLibrarySearchCard extends ConsumerStatefulWidget {
  const WindChimeLibrarySearchCard({
    super.key,
    @visibleForTesting this.initialResultForTest,
    @visibleForTesting this.onPlayTrackForTest,
  });

  final GroupedSearchResultDto? initialResultForTest;
  final void Function(TrackSummaryDto track, TrackFilterDto filter)?
      onPlayTrackForTest;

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

  Future<void> _playFromScope(
    TrackSummaryDto track, {
    required TrackFilterDto filter,
  }) async {
    WindChimeHaptics.tap();
    final testHook = widget.onPlayTrackForTest;
    if (testHook != null) {
      testHook(track, filter);
      return;
    }
    try {
      await rust_pb.setQueueFromFilter(
        filter: filter,
        startTrackId: track.id,
      );
    } catch (_) {
      // Safe no-op in widget tests without live Rust runtime
    }
  }

  void _openEmptyGroup({
    required LibraryTabId tab,
    required SearchGroupMatchDto match,
  }) {
    WindChimeHaptics.tap();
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
            res.albumArtists.isNotEmpty ||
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

    final slivers = <Widget>[const SliverToBoxAdapter(child: SizedBox(height: 10))];
    final configuredTabs = ref.watch(uiPrefsProvider.select((s) => s.tabs));

    void addTrackSliceSection({
      required List<TrackSummaryDto> items,
      required String modeTitle,
      required String sourceBadge,
      required TrackFilterDto filter,
    }) {
      if (items.isEmpty) return;
      slivers.add(
        SliverToBoxAdapter(
          child: _sectionHeader(
            modeTitle: modeTitle,
            sourceBadge: sourceBadge,
            glass: glass,
          ),
        ),
      );
      slivers.add(
        SliverList.builder(
          itemCount: items.length,
          itemBuilder: (context, index) => _SearchTrackRow(
            track: items[index],
            artistLabel: l10n.localizeArtist(items[index].artistDisplay),
            detailSemanticLabel: l10n.trackDetailsLabel,
            onTapPlay: () => unawaited(
              _playFromScope(items[index], filter: filter),
            ),
            onTapDetail: () {
              WindChimeHaptics.tap();
              ref
                  .read(shellNavigationProvider.notifier)
                  .openTrackDetail(items[index].id);
            },
          ),
        ),
      );
    }

    /// W42: For each matched playlist / album / artist / albumArtist / genre / folder,
    /// emit a dedicated scope header (Top-left: category mode, Top-right: `来自 <name>`)
    /// followed directly by the actual matching **song rows** inside that scope!
    void addScopedGroupSections({
      required List<SearchGroupMatchDto> groups,
      required LibraryTabId tab,
      required IconData emptyIcon,
      required TrackFilterDto Function(SearchGroupMatchDto) filterBuilder,
    }) {
      if (groups.isEmpty) return;
      final modeLabel = l10n.libraryTabLabel(tab);
      for (final group in groups) {
        final displayName = l10n.localizeGroupTitle(tab, group.title);
        final sourceBadge = l10n.searchFromLabel(displayName);
        final filter = filterBuilder(group);

        slivers.add(
          SliverToBoxAdapter(
            child: _sectionHeader(
              modeTitle: modeLabel,
              sourceBadge: sourceBadge,
              glass: glass,
            ),
          ),
        );

        if (group.matchedTracks.isNotEmpty) {
          final matched = group.matchedTracks;
          slivers.add(
            SliverList.builder(
              itemCount: matched.length,
              itemBuilder: (context, index) => _SearchTrackRow(
                track: matched[index],
                artistLabel: l10n.localizeArtist(matched[index].artistDisplay),
                detailSemanticLabel: l10n.trackDetailsLabel,
                onTapPlay: () => unawaited(
                  _playFromScope(matched[index], filter: filter),
                ),
                onTapDetail: () {
                  WindChimeHaptics.tap();
                  ref
                      .read(shellNavigationProvider.notifier)
                      .openTrackDetail(matched[index].id);
                },
              ),
            ),
          );
        } else {
          // Graceful fallback only for empty playlists matched strictly by name
          slivers.add(
            SliverToBoxAdapter(
              child: _buildEmptyGroupRow(
                item: group,
                displayName: displayName,
                icon: emptyIcon,
                glass: glass,
                l10n: l10n,
                onTap: () => _openEmptyGroup(tab: tab, match: group),
              ),
            ),
          );
        }
      }
    }

    // Order search sections strictly by the user's `列表选项` tab order!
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
            modeTitle: l10n.libraryTabLabel(LibraryTabId.all),
            sourceBadge: l10n.searchFromAllSongs,
            filter: const TrackFilterDto.all(),
          );
          break;
        case LibraryTabId.favorites:
          addTrackSliceSection(
            items: res.tracks.where((t) => t.isFavorite).toList(growable: false),
            modeTitle: l10n.libraryTabLabel(LibraryTabId.favorites),
            sourceBadge: l10n.searchFromLabel(
              l10n.libraryTabLabel(LibraryTabId.favorites),
            ),
            filter: const TrackFilterDto.favorites(),
          );
          break;
        case LibraryTabId.hiRes:
          addTrackSliceSection(
            items: res.tracks
                .where((t) => t.qualityBadge == QualityBadgeDto.hiRes)
                .toList(growable: false),
            modeTitle: l10n.libraryTabLabel(LibraryTabId.hiRes),
            sourceBadge: l10n.searchFromLabel('Hi-Res'),
            filter: const TrackFilterDto.hiRes(),
          );
          break;
        case LibraryTabId.dsd:
          addTrackSliceSection(
            items: res.tracks
                .where((t) => t.qualityBadge == QualityBadgeDto.dsd)
                .toList(growable: false),
            modeTitle: l10n.libraryTabLabel(LibraryTabId.dsd),
            sourceBadge: l10n.searchFromLabel('DSD'),
            filter: const TrackFilterDto.dsd(),
          );
          break;
        case LibraryTabId.playlists:
          addScopedGroupSections(
            groups: res.playlists,
            tab: LibraryTabId.playlists,
            emptyIcon: Icons.queue_music_rounded,
            filterBuilder: (m) => TrackFilterDto.byPlaylist(
              playlistId: int.tryParse(m.id) ?? 0,
            ),
          );
          break;
        case LibraryTabId.albums:
          addScopedGroupSections(
            groups: res.albums,
            tab: LibraryTabId.albums,
            emptyIcon: Icons.album_rounded,
            filterBuilder: (m) => TrackFilterDto.byAlbum(albumName: m.id),
          );
          break;
        case LibraryTabId.artists:
          addScopedGroupSections(
            groups: res.artists,
            tab: LibraryTabId.artists,
            emptyIcon: Icons.person_rounded,
            filterBuilder: (m) => TrackFilterDto.byArtist(
              artistId: int.tryParse(m.id) ?? 0,
            ),
          );
          break;
        case LibraryTabId.albumArtists:
          addScopedGroupSections(
            groups: res.albumArtists,
            tab: LibraryTabId.albumArtists,
            emptyIcon: Icons.badge_outlined,
            filterBuilder: (m) =>
                TrackFilterDto.byAlbumArtist(albumArtist: m.id),
          );
          break;
        case LibraryTabId.genres:
          addScopedGroupSections(
            groups: res.genres,
            tab: LibraryTabId.genres,
            emptyIcon: Icons.music_note_rounded,
            filterBuilder: (m) => TrackFilterDto.byGenre(genre: m.id),
          );
          break;
        case LibraryTabId.folders:
          addScopedGroupSections(
            groups: res.folders,
            tab: LibraryTabId.folders,
            emptyIcon: Icons.folder_rounded,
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
    required String modeTitle,
    required String sourceBadge,
    required WindChimeGlassTheme glass,
  }) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(6, 12, 6, 5),
      child: Row(
        children: [
          Text(
            modeTitle,
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w700,
              color: glass.foregroundStrongColor,
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Align(
              alignment: Alignment.centerRight,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(10),
                  color: glass.activeChipSurfaceColor,
                ),
                child: Text(
                  sourceBadge,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 10,
                    fontWeight: FontWeight.w600,
                    color: glass.foregroundMutedColor,
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildEmptyGroupRow({
    required SearchGroupMatchDto item,
    required String displayName,
    required IconData icon,
    required WindChimeGlassTheme glass,
    required WindChimeL10n l10n,
    required VoidCallback onTap,
  }) {
    return SizedBox(
      height: 52,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 6),
          child: Row(
            children: [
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
                      displayName,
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
            ],
          ),
        ),
      ),
    );
  }
}

/// Strictly isolated search track row: left `Expanded` handles tap-to-play while the right
/// `30×30` circular 3-dot `WindChimeTactileButton` is a sibling outside the play gesture
/// arena so tapping Details NEVER simultaneously triggers playback!
class _SearchTrackRow extends StatefulWidget {
  const _SearchTrackRow({
    required this.track,
    required this.artistLabel,
    required this.detailSemanticLabel,
    required this.onTapPlay,
    required this.onTapDetail,
  });

  final TrackSummaryDto track;
  final String artistLabel;
  final String detailSemanticLabel;
  final VoidCallback onTapPlay;
  final VoidCallback onTapDetail;

  @override
  State<_SearchTrackRow> createState() => _SearchTrackRowState();
}

class _SearchTrackRowState extends State<_SearchTrackRow> {
  bool _pressed = false;
  Offset? _downPos;

  void _onDown(PointerDownEvent e) {
    final scrollPos = Scrollable.maybeOf(context)?.position;
    if (scrollPos != null && scrollPos.isScrollingNotifier.value) {
      _downPos = null;
      return;
    }
    _downPos = e.position;
    if (!_pressed) setState(() => _pressed = true);
  }

  void _onMove(PointerMoveEvent e) {
    if (_downPos != null && (e.position - _downPos!).distance > 8.0) {
      _downPos = null;
      if (_pressed) setState(() => _pressed = false);
    }
  }

  void _clear() {
    _downPos = null;
    if (_pressed) setState(() => _pressed = false);
  }

  @override
  Widget build(BuildContext context) {
    final glass = WindChimeGlassTheme.of(context);
    final specs = formatAudioSpecLines(
      sampleRateHz: widget.track.sampleRateHz,
      bitDepth: widget.track.bitDepth,
      bitrateBps: widget.track.bitrateBps,
      badge: widget.track.qualityBadge,
    );

    return AnimatedScale(
      scale: _pressed ? WindChimeMotion.scaleContainerPress : 1.0,
      duration: WindChimeMotion.medium,
      curve: WindChimeMotion.jelly,
      child: SizedBox(
        height: 60,
        child: Row(
          children: [
            // Play tap area strictly isolated from trailing 3-dot detail button!
            Expanded(
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: widget.onTapPlay,
                child: Listener(
                  onPointerDown: _onDown,
                  onPointerMove: _onMove,
                  onPointerUp: (_) => _clear(),
                  onPointerCancel: (_) => _clear(),
                  child: Padding(
                    padding: const EdgeInsets.only(left: 6, right: 6),
                    child: Row(
                      children: [
                        WindChimeCoverImage(
                          coverPath: widget.track.thumbCoverPath,
                          size: 36,
                          borderRadius: BorderRadius.circular(8),
                          cacheDimension: 96,
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Column(
                            mainAxisAlignment: MainAxisAlignment.center,
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                widget.track.title,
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
                                '${widget.artistLabel} · ${specs.line1}',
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
                      ],
                    ),
                  ),
                ),
              ),
            ),

            // Isolated sibling 30×30 detail button (NEVER bubbles into play!)
            Padding(
              padding: const EdgeInsets.only(right: 4),
              child: WindChimeTactileButton(
                key: ValueKey<String>('search_track_detail_${widget.track.id}'),
                useGlassContainer: true,
                width: 30,
                height: 30,
                minTouchSize: 36,
                circularHitTest: true,
                borderRadius: BorderRadius.circular(15),
                pressedScale: WindChimeMotion.scaleIconPress,
                semanticLabel: widget.detailSemanticLabel,
                onTap: widget.onTapDetail,
                builder: (_, fg, _) => Icon(
                  Icons.more_horiz_rounded,
                  size: 16,
                  color: fg,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
