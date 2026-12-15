import 'dart:async';
import 'dart:ui';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge.dart' show Int64List;
import 'package:material_ui/material_ui.dart';
import 'package:windchime/app/shell/navigation_state.dart';
import 'package:windchime/app/state/windchime_state.dart';
import 'package:windchime/app/theme/windchime_glass_theme.dart';
import 'package:windchime/app/theme/windchime_l10n.dart';
import 'package:windchime/app/theme/windchime_motion.dart';
import 'package:windchime/app/widgets/ambient_cover_backdrop.dart';
import 'package:windchime/app/widgets/feather_mask.dart';
import 'package:windchime/app/widgets/glass_container.dart';
import 'package:windchime/app/widgets/glass_scrollbar.dart';
import 'package:windchime/app/widgets/marquee_text.dart';
import 'package:windchime/app/widgets/tactile_glass_button.dart';
import 'package:windchime/app/widgets/windchime_icons.dart';
import 'package:windchime/features/library/tab_editor_modal.dart';
import 'package:windchime/features/library/track_detail_modal.dart';
import 'package:windchime/src/rust/api/commands/library.dart' as rust_lib;
import 'package:windchime/src/rust/api/commands/playback.dart' as rust_pb;
import 'package:windchime/src/rust/api/dto.dart';

/// Page 2: 1:1 Native Local Music Library reproducing `files/` (`ref2_all_songs.png`,
/// `ref2_p2.png`, `ref2_list_options.png`, `ref2_track_detail_real.png`) + D13 rules:
///
/// - Search button shielded for upcoming redesign; `外部歌曲` & `音乐目录` removed.
/// - Top-right 4-dot button morphs **in-place** (`300ms jelly`) into Stage 1 small menu
///   (`列表选项`) and Stage 2 (`列表选项` in-place FLIP reorder editor).
/// - Category bar (`.choice_bar`): double-layered press bounce (`0.95` whole bar + `0.95` tab)
///   with pure `active_color` highlight & `30px` horizontal feather.
/// - Main card (`.files_main_bar`): simultaneous dual-card vertical bottom-sheet swap
///   (`300ms cubic-bezier(0.34, 1.56, 0.64, 1)`, zero fade!), flat `62px` track rows without
///   per-row glass borders (120fps!), `28×28` circular glass 3-dot button, and card-scoped
///   blurred minimalist Track Detail popup.
class WindChimeLibraryPage extends ConsumerStatefulWidget {
  const WindChimeLibraryPage({super.key});

  @override
  ConsumerState<WindChimeLibraryPage> createState() =>
      _WindChimeLibraryPageState();
}

class _WindChimeLibraryPageState extends ConsumerState<WindChimeLibraryPage>
    with SingleTickerProviderStateMixin {
  static const double _trackRowExtent = 65.0; // 62px height + 3px margin-bottom
  static const double _groupRowExtent = 62.5; // 50px height + 12.5px margin-bottom
  static const int _pageSize = 200;

  late final AnimationController _cardSwapController;
  late LibraryTabId _visibleTab;
  LibraryDrillDown? _visibleDrill;
  late LibraryTabId _pendingTab;
  LibraryDrillDown? _pendingDrill;
  late LibraryTabId _lastCardSwapTab;
  int _loadEpoch = 0;

  bool _loading = false;
  String? _error;

  List<TrackSummaryDto> _tracks = const [];
  int _totalTrackCount = 0;
  bool _hasMoreTracks = false;

  List<GroupSummaryDto> _groups = const [];
  FolderListingDto? _folderListing;

  String _lastLoadKey = '';
  bool _choiceBarPressed = false;
  bool _fourDotPressed = false;

  final ScrollController _contentScrollController = ScrollController();

  // Keeps backdrop mounted during 300ms ease blur fade-out when closing 4-dot morph menu
  bool _menuBackdropMounted = false;
  Timer? _menuBackdropTimer;

  @override
  void initState() {
    super.initState();
    final nav = ref.read(shellNavigationProvider);
    _visibleTab = nav.activeLibraryTab;
    _visibleDrill = nav.libraryDrillDown;
    _pendingTab = _visibleTab;
    _pendingDrill = _visibleDrill;
    _lastCardSwapTab = _visibleTab;

    _cardSwapController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 145), // Crisp slide-out first
      reverseDuration: const Duration(milliseconds: 270), // Springy enter after
      value: 0.0,
    )..addStatusListener((status) {
        if (status == AnimationStatus.completed && mounted) {
          // Old card has cleanly exited off-screen -> swap to target & spring new card in!
          setState(() {
            _visibleTab = _pendingTab;
            _visibleDrill = _pendingDrill;
          });
          _cardSwapController.reverse();
        }
      });
  }

  @override
  void dispose() {
    _menuBackdropTimer?.cancel();
    _contentScrollController.dispose();
    _cardSwapController.dispose();
    super.dispose();
  }

  void _scheduleOutThenInCardSwap(LibraryTabId tab, LibraryDrillDown? drill) {
    _pendingTab = tab;
    _pendingDrill = drill;
    if (_cardSwapController.status == AnimationStatus.forward) {
      // Already sliding old card out: simply retarget and let completion swap cleanly!
      return;
    }
    _cardSwapController.forward();
  }

  /// True for hierarchical categories that always display the embedded top path bar
  /// (at both root and drilled-down levels so layout never jumps!).
  bool _hasEmbeddedPathHeader(LibraryTabId tab, LibraryDrillDown? drill) {
    if (drill != null) return true;
    return tab == LibraryTabId.folders ||
        tab == LibraryTabId.playlists ||
        tab == LibraryTabId.artists ||
        tab == LibraryTabId.albums ||
        tab == LibraryTabId.albumArtists ||
        tab == LibraryTabId.genres;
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
    final int epoch = ++_loadEpoch;
    if (!append) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }

    try {
      final tab = nav.activeLibraryTab;
      final drill = nav.libraryDrillDown;

      // 1. Folder browser mode with breadcrumbs & `.m3u` listings (and infinite track pagination)
      if (tab == LibraryTabId.folders && drill?.groupId == null) {
        final currentDir = (drill != null && drill.folderStack.isNotEmpty)
            ? drill.folderStack.last
            : null;
        if (append && currentDir != null) {
          final page = await rust_lib.queryTracks(
            filter: TrackFilterDto.byFolder(dirPath: currentDir),
            page: PageRequestDto(offset: _tracks.length, limit: _pageSize),
          );
          if (!mounted || epoch != _loadEpoch) return;
          setState(() {
            _tracks = [..._tracks, ...page.items];
            _totalTrackCount = page.totalCount;
            _hasMoreTracks = page.hasMore;
            _loading = false;
          });
          return;
        }
        final listing = await rust_lib.listFolderEntries(dirPath: currentDir);
        if (!mounted || epoch != _loadEpoch) return;
        setState(() {
          _folderListing = listing;
          _tracks = listing.tracks;
          _totalTrackCount = listing.tracks.length;
          _hasMoreTracks = currentDir != null && listing.tracks.length >= 500;
          _groups = const [];
          _loading = false;
        });
        return;
      }

      // 2. First-level group tabs (Artist / Album / AlbumArtist / Genre / Playlist)
      final groupKind = _groupKindForTab(tab);
      if (groupKind != null && drill == null) {
        final page = await rust_lib.queryGroups(
          kind: groupKind,
          page: const PageRequestDto(offset: 0, limit: 500),
        );
        if (!mounted || epoch != _loadEpoch) return;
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

      // 3. Flat or drilled-down track list
      final filter = _trackFilterFor(tab, drill);
      final offset = append ? _tracks.length : 0;
      final page = await rust_lib.queryTracks(
        filter: filter,
        page: PageRequestDto(offset: offset, limit: _pageSize),
      );
      if (!mounted || epoch != _loadEpoch) return;
      setState(() {
        _tracks = append ? [..._tracks, ...page.items] : page.items;
        _totalTrackCount = page.totalCount;
        _hasMoreTracks = page.hasMore;
        _groups = const [];
        _folderListing = null;
        _loading = false;
      });
    } catch (e) {
      if (!mounted || epoch != _loadEpoch) return;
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
      _ => const TrackFilterDto.all(),
    };
  }

  /// Builds the COMPLETE playback queue directly inside Rust SQLite (supporting
  /// 1k / 10k / 1M+ tracks & `.m3u` playlists with zero 200-item truncation!).
  Future<void> _playTrackFromCurrentView({
    required LibraryTabId tab,
    required LibraryDrillDown? drill,
    required TrackSummaryDto track,
    required List<TrackSummaryDto> fallbackList,
    required int fallbackIndex,
  }) async {
    HapticFeedback.selectionClick();
    if (tab == LibraryTabId.folders && drill?.groupId == null) {
      final dirPath =
          _folderListing?.currentPath ??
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
        final ids = Int64List.fromList(fallbackList.map((t) => t.id).toList());
        await rust_pb.setQueueAndPlay(
          trackIds: ids,
          startIndex: fallbackIndex,
        );
      }
      return;
    }

    final filter = _trackFilterFor(tab, drill);
    await rust_pb.setQueueFromFilter(filter: filter, startTrackId: track.id);
  }

  void _syncMenuBackdrop(bool open) {
    if (open) {
      _menuBackdropTimer?.cancel();
      _menuBackdropMounted = true;
    } else if (_menuBackdropMounted && _menuBackdropTimer == null) {
      _menuBackdropTimer = Timer(WindChimeMotion.standard, () {
        _menuBackdropTimer = null;
        if (!mounted) return;
        setState(() => _menuBackdropMounted = false);
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final nav = ref.watch(shellNavigationProvider);
    final visibleTabs = ref.watch(
      uiPrefsProvider.select((s) => s.visibleTabs),
    );
    final sync = ref.watch(librarySyncProvider);
    final engineReady = ref.watch(
      engineBootstrapProvider.select((s) => s.ready),
    );
    final glass = WindChimeGlassTheme.of(context);
    final l10n = ref.watch(windChimeL10nProvider);

    final nextKey = _computeLoadKey(nav, sync, engineReady);
    if (engineReady && nextKey != _lastLoadKey) {
      _lastLoadKey = nextKey;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) unawaited(_loadCurrentView());
      });
    }

    // Sequential "Out-Then-In" card transition ONLY when switching top-level category tabs!
    // Drilling into/out of sub-items (artist / album / playlist / folder) updates in-place with ZERO card bounce.
    if (nav.activeLibraryTab != _lastCardSwapTab) {
      _lastCardSwapTab = nav.activeLibraryTab;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          _scheduleOutThenInCardSwap(
            nav.activeLibraryTab,
            nav.libraryDrillDown,
          );
        }
      });
    } else if (_visibleTab == nav.activeLibraryTab) {
      _visibleDrill = nav.libraryDrillDown;
    }
    final LibraryDrillDown? renderedDrill = _visibleTab == nav.activeLibraryTab
        ? nav.libraryDrillDown
        : _visibleDrill;

    final media = MediaQuery.of(context);
    final screenW = media.size.width;
    final screenH = media.size.height;
    final contentWidth = (screenW * 0.90).clamp(280.0, 520.0);
    final sideMargin = ((screenW - contentWidth) * 0.5).clamp(
      12.0,
      double.infinity,
    );
    final headerTop = media.padding.top + 22.0;

    final bool isMenuStage1 = nav.activeModal == ActiveModalKind.libraryMenu;
    final bool isMenuStage2 = nav.activeModal == ActiveModalKind.tabEditor;
    final bool isMorphOpen = isMenuStage1 || isMenuStage2;
    _syncMenuBackdrop(isMorphOpen);

    final int? detailTrackId = nav.activeModal == ActiveModalKind.trackDetail
        ? nav.detailTrackId
        : null;

    // Exact `#files_detail` 3-stage morph geometry (`files_detail..css:1-41`)
    final double morphRight = isMenuStage2
        ? sideMargin
        : (isMenuStage1 ? screenW * 0.20 : sideMargin);
    final double morphTop = isMenuStage2
        ? (media.padding.top + screenH * 0.06)
        : (isMenuStage1 ? screenH * 0.25 : headerTop - 6.0);
    final double morphWidth = isMenuStage2
        ? contentWidth
        : (isMenuStage1 ? screenW * 0.60 : 50.0);
    final double morphHeight = isMenuStage2
        ? (screenH * 0.66).clamp(320.0, 620.0)
        : (isMenuStage1 ? 114.0 : 50.0);
    final double morphRadius = isMenuStage2 ? 25.0 : (isMenuStage1 ? 20.0 : 25.0);

    return Stack(
      fit: StackFit.expand,
      children: [
        // Main Library Column
        Padding(
          padding: EdgeInsets.only(top: headerTop),
          child: Center(
            child: SizedBox(
              width: contentWidth,
              child: Column(
                children: [
                  // Header Row (`files/index.html:33`): `文件浏览` left (4-dot floats on top!)
                  SizedBox(
                    height: 38,
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: Text(
                        l10n.libraryHeaderTitle,
                        style: TextStyle(
                          fontSize: 28,
                          fontWeight: FontWeight.w700,
                          height: 1.1,
                          color: glass.foregroundStrongColor,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: 22),

                  // Category Bar (`.choice_bar`: 90% × 50px, double-layered 0.95 press bounce!)
                  Listener(
                    onPointerDown: (_) =>
                        setState(() => _choiceBarPressed = true),
                    onPointerUp: (_) =>
                        setState(() => _choiceBarPressed = false),
                    onPointerCancel: (_) =>
                        setState(() => _choiceBarPressed = false),
                    child: AnimatedScale(
                      scale: _choiceBarPressed
                          ? WindChimeMotion.scaleContainerPress
                          : 1.0,
                      duration: WindChimeMotion.fast,
                      curve: Curves.ease,
                      child: WindChimeGlassContainer(
                        forceBackdropBlur: true,
                        backdropSigma: 10,
                        height: 50,
                        borderRadius: BorderRadius.circular(25),
                        child: WindChimeFeatherMask(
                          preset: WindChimeFeatherPreset.horizontalChoiceBar,
                          child: ListView.separated(
                            scrollDirection: Axis.horizontal,
                            physics: const BouncingScrollPhysics(),
                            padding: const EdgeInsets.symmetric(horizontal: 12),
                            itemCount: visibleTabs.length,
                            separatorBuilder: (_, _) => Center(
                              child: Container(
                                width: 2,
                                height: 20,
                                margin: const EdgeInsets.symmetric(
                                  horizontal: 3,
                                ),
                                decoration: BoxDecoration(
                                  color: glass.dividerColor,
                                  borderRadius: BorderRadius.circular(1),
                                ),
                              ),
                            ),
                            itemBuilder: (context, index) {
                              final tab = visibleTabs[index];
                              final selected = nav.activeLibraryTab == tab;
                              return _ChoiceTabItem(
                                label: l10n.libraryTabLabel(tab),
                                selected: selected,
                                glass: glass,
                                onTap: () {
                                  HapticFeedback.selectionClick();
                                  ref
                                      .read(shellNavigationProvider.notifier)
                                      .selectLibraryTab(tab);
                                },
                              );
                            },
                          ),
                        ),
                      ),
                    ),
                  ),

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
                              l10n.scanningProgress(
                                sync.scanned,
                                sync.total,
                                sync.currentFile,
                              ),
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

                  const SizedBox(height: 18),

                  // Sequential "Out-Then-In" `.files_main_bar` Card Transition:
                  // Old card exits downward cleanly FIRST (145ms easeInCubic), then new card
                  // springs up from the bottom (270ms snappyPress) — ZERO overlapping cards!
                  // All sub-item paths/breadcrumbs are embedded INSIDE the top of the card!
                  Expanded(
                    child: Padding(
                      padding: EdgeInsets.only(
                        bottom: media.padding.bottom + 140,
                      ),
                      child: AnimatedBuilder(
                        animation: _cardSwapController,
                        builder: (context, child) {
                          final v = _cardSwapController.value;
                          final bool entering =
                              _cardSwapController.status ==
                              AnimationStatus.reverse;
                          final double visibleProgress = entering
                              ? WindChimeMotion.snappyPress.transform(
                                  (1.0 - v).clamp(0.0, 1.0),
                                )
                              : 1.0 -
                                    Curves.easeInCubic.transform(
                                      v.clamp(0.0, 1.0),
                                    );
                          final double dy = (1.0 - visibleProgress) * 1.12;
                          return FractionalTranslation(
                            translation: Offset(0, dy),
                            child: child,
                          );
                        },
                        child: RepaintBoundary(
                          child: WindChimeGlassContainer(
                            borderRadius: BorderRadius.circular(25),
                            child: Stack(
                              fit: StackFit.expand,
                              children: [
                                Column(
                                  children: [
                                    if (_hasEmbeddedPathHeader(
                                      _visibleTab,
                                      renderedDrill,
                                    ))
                                      _buildEmbeddedPathHeader(
                                        _visibleTab,
                                        renderedDrill,
                                        glass,
                                        l10n,
                                      ),
                                    Expanded(
                                      child: WindChimeGlassScrollbar(
                                        controller: _contentScrollController,
                                        rightInset: 4.5,
                                        topInset: 14,
                                        bottomInset: 18,
                                        thumbWidth: 6.5,
                                        hitWidth: 16.5,
                                        minThumbHeight: 44,
                                        child: Padding(
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 14,
                                          ),
                                          child: _buildMainContent(
                                            tab: _visibleTab,
                                            drill: renderedDrill,
                                            glass: glass,
                                            l10n: l10n,
                                            bottomPad: 20,
                                          ),
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                                // Scoped Card-Only Blurred Minimalist Track Detail (`ref2_track_detail_real.png`)!
                                WindChimeTrackDetailCardOverlay(
                                  trackId: detailTrackId,
                                  onClose: () => ref
                                      .read(shellNavigationProvider.notifier)
                                      .closeModal(),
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
          ),
        ),

        // Fullscreen Backdrop behind in-place morphing `#files_detail` menu:
        // Directly animates Gaussian blur sigma `0 <-> 10` (`300ms ease`) so Impeller/Skia
        // renders a genuine smooth progressive blur fade instead of popping abruptly!
        if (_menuBackdropMounted)
          Positioned.fill(
            child: IgnorePointer(
              ignoring: !isMorphOpen,
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () =>
                    ref.read(shellNavigationProvider.notifier).closeModal(),
                child: TweenAnimationBuilder<double>(
                  tween: Tween<double>(begin: 0.0, end: isMorphOpen ? 1.0 : 0.0),
                  duration: WindChimeMotion.standard,
                  curve: Curves.ease,
                  builder: (context, t, _) {
                    final sigma = (t * 10.0).clamp(0.0, 10.0);
                    if (sigma <= 0.05) {
                      return const ColoredBox(color: Colors.transparent);
                    }
                    return BackdropFilter(
                      filter: ImageFilter.blur(sigmaX: sigma, sigmaY: sigma),
                      child: ColoredBox(
                        color: Colors.black.withValues(alpha: 0.02 * t),
                      ),
                    );
                  },
                ),
              ),
            ),
          ),

        // 1:1 In-Place Morphing `#files_detail` Container:
        // Collapsed 50×50 4-dot circle -> Stage 1 Small Menu (`列表选项`) -> Stage 2 FLIP Editor!
        AnimatedPositioned(
          duration: WindChimeMotion.standard,
          curve: WindChimeMotion.jelly,
          right: morphRight,
          top: morphTop,
          width: morphWidth,
          height: morphHeight,
          child: AnimatedScale(
            scale: (!isMorphOpen && _fourDotPressed)
                ? WindChimeMotion.scaleButtonPress
                : 1.0,
            duration: _fourDotPressed
                ? const Duration(milliseconds: 110)
                : WindChimeMotion.standard,
            curve: _fourDotPressed
                ? Curves.easeOutCubic
                : WindChimeMotion.jelly,
            child: WindChimeGlassContainer(
              forceBackdropBlur: true,
              backdropSigma: 10,
              borderRadius: BorderRadius.circular(morphRadius),
              child: Stack(
                fit: StackFit.expand,
                children: [
                  // Stage 0: 4-dot icon (`right: 0 <-> -50`, `300ms jelly`)
                  AnimatedPositioned(
                    duration: WindChimeMotion.standard,
                    curve: WindChimeMotion.jelly,
                    right: isMorphOpen ? -50.0 : 0.0,
                    top: 0,
                    width: 50,
                    height: 50,
                    child: IgnorePointer(
                      ignoring: isMorphOpen,
                      child: Semantics(
                        container: true,
                        button: true,
                        label: l10n.libraryTabSettings,
                        child: Listener(
                          behavior: HitTestBehavior.opaque,
                          onPointerDown: (_) =>
                              setState(() => _fourDotPressed = true),
                          onPointerUp: (_) {
                            setState(() => _fourDotPressed = false);
                            ref
                                .read(shellNavigationProvider.notifier)
                                .openModal(ActiveModalKind.libraryMenu);
                          },
                          onPointerCancel: (_) =>
                              setState(() => _fourDotPressed = false),
                          child: Center(
                            child: TweenAnimationBuilder<Color?>(
                              tween: ColorTween(
                                end:
                                    (_fourDotPressed &&
                                        glass.buttonHighlightEnabled)
                                    ? glass.accentColor
                                    : glass.foregroundStrongColor,
                              ),
                              duration: WindChimeMotion.standard,
                              curve: Curves.ease,
                              builder: (_, color, _) => WindChimeIcon(
                                WindChimeIconData.fourDots,
                                size: 26,
                                color: color ?? glass.foregroundStrongColor,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),

                  // Stage 1: Small Menu (`列表选项` centered, ready for future actions!)
                  if (isMenuStage1)
                    AnimatedOpacity(
                      opacity: isMenuStage1 ? 1.0 : 0.0,
                      duration: const Duration(milliseconds: 220),
                      child: Center(
                        child: _buildDetailMenuOption(
                          glass: glass,
                          icon: WindChimeIconData.listOptions,
                          label: l10n.listOptions,
                          onTap: () => ref
                              .read(shellNavigationProvider.notifier)
                              .openModal(ActiveModalKind.tabEditor),
                        ),
                      ),
                    ),

                  // Stage 2: List Options FLIP Reorder Editor
                  if (isMenuStage2)
                    WindChimeTabEditorContent(
                      onBack: () => ref
                          .read(shellNavigationProvider.notifier)
                          .openModal(ActiveModalKind.libraryMenu),
                    ),
                ],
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
            width: 44,
            height: 44,
            borderRadius: BorderRadius.circular(22),
            alignment: Alignment.center,
            child: WindChimeIcon(icon, size: 22, color: fg),
          ),
          const SizedBox(height: 6),
          Text(
            label,
            style: TextStyle(
              fontSize: 11.5,
              fontWeight: FontWeight.w600,
              color: glass.foregroundColor,
            ),
          ),
        ],
      ),
    );
  }

  /// Embedded in-card top path / breadcrumb header for Folder, Playlist, Album,
  /// Artist, AlbumArtist, and Genre views — present at BOTH root and sub-item levels
  /// for visual continuity and zero vertical layout jump!
  Widget _buildEmbeddedPathHeader(
    LibraryTabId tab,
    LibraryDrillDown? drill,
    WindChimeGlassTheme glass,
    WindChimeL10n l10n,
  ) {
    if (tab == LibraryTabId.folders && drill?.groupId == null) {
      final stack = drill?.folderStack ?? const <String>[];
      return Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
            child: SizedBox(
              height: 32,
              child: Row(
                children: [
                  if (stack.isNotEmpty) ...[
                    WindChimeTactileButton(
                      useGlassContainer: true,
                      width: 30,
                      height: 30,
                      minTouchSize: 34,
                      circularHitTest: true,
                      borderRadius: BorderRadius.circular(15),
                      pressedScale: WindChimeMotion.scaleButtonPress,
                      semanticLabel: l10n.returnParentDir,
                      onTap: () => ref
                          .read(shellNavigationProvider.notifier)
                          .consumeBack(),
                      builder: (_, fg, _) => WindChimeIcon(
                        WindChimeIconData.chevronBack,
                        size: 16,
                        color: fg,
                      ),
                    ),
                    const SizedBox(width: 8),
                  ],
                  Expanded(
                    child: WindChimeFeatherMask(
                      preset: WindChimeFeatherPreset.horizontal8,
                      child: ListView(
                        scrollDirection: Axis.horizontal,
                        padding: const EdgeInsets.symmetric(horizontal: 6),
                        children: [
                          _crumbChip(
                            label: l10n.musicRootDir,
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
                                size: 15,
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
                    ),
                  ),
                ],
              ),
            ),
          ),
          Container(
            height: 1,
            margin: const EdgeInsets.symmetric(horizontal: 18),
            color: glass.dividerColor,
          ),
        ],
      );
    }

    // Root-level path indicator for drillable group tabs (Playlists / Artists / Albums / Album Artists / Genres)
    if (drill == null) {
      return Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
            child: SizedBox(
              height: 32,
              child: Row(
                children: [
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      l10n.libraryTabLabel(tab),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w700,
                        color: glass.foregroundStrongColor,
                      ),
                    ),
                  ),
                  if (!_loading)
                    Text(
                      l10n.groupCountLabel(_totalTrackCount),
                      style: TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w600,
                        color: glass.foregroundMutedColor,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                ],
              ),
            ),
          ),
          Container(
            height: 1,
            margin: const EdgeInsets.symmetric(horizontal: 18),
            color: glass.dividerColor,
          ),
        ],
      );
    }

    final parentLabel = l10n.libraryTabLabel(drill.tab);
    final drillTitle = l10n.localizeGroupTitle(drill.tab, drill.title);
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
          child: SizedBox(
            height: 32,
            child: Row(
              children: [
                WindChimeTactileButton(
                  useGlassContainer: true,
                  width: 30,
                  height: 30,
                  minTouchSize: 34,
                  circularHitTest: true,
                  borderRadius: BorderRadius.circular(15),
                  pressedScale: WindChimeMotion.scaleButtonPress,
                  semanticLabel: l10n.returnToTab(parentLabel),
                  onTap: () =>
                      ref.read(shellNavigationProvider.notifier).consumeBack(),
                  builder: (_, fg, _) => WindChimeIcon(
                    WindChimeIconData.chevronBack,
                    size: 16,
                    color: fg,
                  ),
                ),
                const SizedBox(width: 10),
                GestureDetector(
                  onTap: () =>
                      ref.read(shellNavigationProvider.notifier).consumeBack(),
                  child: Text(
                    parentLabel,
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w500,
                      color: glass.foregroundMutedColor,
                    ),
                  ),
                ),
                Icon(
                  Icons.chevron_right_rounded,
                  size: 15,
                  color: glass.foregroundMutedColor,
                ),
                Expanded(
                  child: Text(
                    drillTitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 13.5,
                      fontWeight: FontWeight.w700,
                      color: glass.foregroundStrongColor,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Text(
                  l10n.trackCountLabel(_totalTrackCount),
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w600,
                    color: glass.foregroundMutedColor,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ],
            ),
          ),
        ),
        Container(
          height: 1,
          margin: const EdgeInsets.symmetric(horizontal: 18),
          color: glass.dividerColor,
        ),
      ],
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
              fontSize: 13,
              fontWeight: active ? FontWeight.w700 : FontWeight.w500,
              color: active
                  ? glass.foregroundStrongColor
                  : glass.foregroundMutedColor,
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildMainContent({
    required LibraryTabId tab,
    required LibraryDrillDown? drill,
    required WindChimeGlassTheme glass,
    required WindChimeL10n l10n,
    required double bottomPad,
  }) {
    if (_loading) {
      return Center(child: CircularProgressIndicator(color: glass.accentColor));
    }
    if (_error != null) {
      return Center(
        child: Text(
          l10n.libraryLoadFailed(_error!),
          textAlign: TextAlign.center,
          style: TextStyle(color: glass.foregroundColor),
        ),
      );
    }

    // Folder View (subfolders + `.m3u` playlists + paginated direct tracks)
    if (tab == LibraryTabId.folders &&
        drill?.groupId == null &&
        _folderListing != null) {
      final listing = _folderListing!;
      final empty =
          listing.folders.isEmpty &&
          listing.playlists.isEmpty &&
          _tracks.isEmpty;
      if (empty) {
        return _buildEmptyLibraryPrompt(glass, l10n);
      }
      return NotificationListener<ScrollNotification>(
        onNotification: (notification) {
          if (_hasMoreTracks &&
              !_loading &&
              notification.metrics.pixels >=
                  notification.metrics.maxScrollExtent - 320) {
            unawaited(_loadCurrentView(append: true));
          }
          return false;
        },
        child: WindChimeFeatherMask(
          preset: WindChimeFeatherPreset.vertical25,
          child: CustomScrollView(
            controller: _contentScrollController,
            physics: const BouncingScrollPhysics(
              parent: AlwaysScrollableScrollPhysics(),
            ),
            slivers: [
              const SliverToBoxAdapter(child: SizedBox(height: 10)),
              if (listing.folders.isNotEmpty)
                SliverFixedExtentList.builder(
                  itemExtent: _groupRowExtent,
                  itemCount: listing.folders.length,
                  itemBuilder: (context, index) =>
                      _buildFolderRow(listing.folders[index], glass),
                ),
              if (listing.playlists.isNotEmpty)
                SliverFixedExtentList.builder(
                  itemExtent: _groupRowExtent,
                  itemCount: listing.playlists.length,
                  itemBuilder: (context, index) =>
                      _buildFolderPlaylistRow(listing.playlists[index], glass),
                ),
              if (_tracks.isNotEmpty)
                SliverFixedExtentList.builder(
                  itemExtent: _trackRowExtent,
                  itemCount: _tracks.length,
                  itemBuilder: (context, index) {
                    final track = _tracks[index];
                    return _LibraryTrackRow(
                      track: track,
                      artistLabel: l10n.localizeArtist(track.artistDisplay),
                      detailSemanticLabel: l10n.trackDetailsLabel,
                      onTapPlay: () => unawaited(
                        _playTrackFromCurrentView(
                          tab: tab,
                          drill: drill,
                          track: track,
                          fallbackList: _tracks,
                          fallbackIndex: index,
                        ),
                      ),
                      onTapDetail: () => ref
                          .read(shellNavigationProvider.notifier)
                          .openTrackDetail(track.id),
                    );
                  },
                ),
              SliverToBoxAdapter(child: SizedBox(height: bottomPad)),
            ],
          ),
        ),
      );
    }

    // Grouped Dimension View (Artist / Album / AlbumArtist / Genre / Playlist)
    if (_groups.isNotEmpty) {
      return WindChimeFeatherMask(
        preset: WindChimeFeatherPreset.vertical25,
        child: CustomScrollView(
          controller: _contentScrollController,
          physics: const BouncingScrollPhysics(
            parent: AlwaysScrollableScrollPhysics(),
          ),
          slivers: [
            SliverPadding(
              padding: EdgeInsets.only(top: 10, bottom: bottomPad),
              sliver: SliverFixedExtentList.builder(
                itemExtent: _groupRowExtent,
                itemCount: _groups.length,
                itemBuilder: (context, index) {
                  final g = _groups[index];
                  return _buildGroupRow(g, tab, glass, l10n);
                },
              ),
            ),
          ],
        ),
      );
    }

    if (_tracks.isEmpty) {
      return _buildEmptyLibraryPrompt(glass, l10n);
    }

    // Virtualized Flat Track List (`SliverFixedExtentList`, NO per-row glass borders!)
    return NotificationListener<ScrollNotification>(
      onNotification: (notification) {
        if (_hasMoreTracks &&
            !_loading &&
            notification.metrics.pixels >=
                notification.metrics.maxScrollExtent - 320) {
          unawaited(_loadCurrentView(append: true));
        }
        return false;
      },
      child: WindChimeFeatherMask(
        preset: WindChimeFeatherPreset.vertical25,
        child: CustomScrollView(
          key: PageStorageKey<String>(
            'tracks_${tab.key}_${drill?.groupId ?? "root"}',
          ),
          controller: _contentScrollController,
          physics: const BouncingScrollPhysics(
            parent: AlwaysScrollableScrollPhysics(),
          ),
          slivers: [
            SliverPadding(
              padding: EdgeInsets.only(
                top: drill != null ? 10 : 16,
                bottom: bottomPad,
              ),
              sliver: SliverFixedExtentList.builder(
                itemExtent: _trackRowExtent,
                itemCount: _tracks.length,
                itemBuilder: (context, index) {
                  final track = _tracks[index];
                  return _LibraryTrackRow(
                    track: track,
                    artistLabel: l10n.localizeArtist(track.artistDisplay),
                    detailSemanticLabel: l10n.trackDetailsLabel,
                    onTapPlay: () => unawaited(
                      _playTrackFromCurrentView(
                        tab: tab,
                        drill: drill,
                        track: track,
                        fallbackList: _tracks,
                        fallbackIndex: index,
                      ),
                    ),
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

  Widget _buildEmptyLibraryPrompt(
    WindChimeGlassTheme glass,
    WindChimeL10n l10n,
  ) {
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            l10n.noTracksTitle,
            style: TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.w600,
              color: glass.foregroundStrongColor,
            ),
          ),
          const SizedBox(height: 10),
          Text(
            l10n.noTracksHint,
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 13,
              height: 1.5,
              color: glass.foregroundMutedColor,
            ),
          ),
          const SizedBox(height: 18),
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
            builder: (_, fg, _) => Text(
              l10n.goToAddFolders,
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w700,
                color: fg,
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// Exact flat group/playlist row (`ref2_p2.png`, `get_play_list_songs.js`):
  /// `height: 50`, `25×25` circular cover or subtle circular badge + `13px w700` title.
  Widget _buildGroupRow(
    GroupSummaryDto group,
    LibraryTabId tab,
    WindChimeGlassTheme glass,
    WindChimeL10n l10n,
  ) {
    final bool isPlaylist = tab == LibraryTabId.playlists;
    final displayTitle = l10n.localizeGroupTitle(tab, group.title);
    return Padding(
      padding: const EdgeInsets.only(bottom: 12.5),
      child: _FlatPressRow(
        height: 50,
        onTap: () => ref
            .read(shellNavigationProvider.notifier)
            .pushLibraryGroup(tab, group.id, group.title),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10),
          child: Row(
            children: [
              if (group.thumbCoverPath != null &&
                  group.thumbCoverPath!.isNotEmpty &&
                  !isPlaylist)
                WindChimeCoverImage(
                  coverPath: group.thumbCoverPath,
                  size: 28,
                  borderRadius: BorderRadius.circular(14),
                  cacheDimension: 96,
                )
              else
                Container(
                  width: 28,
                  height: 28,
                  decoration: BoxDecoration(
                    color: glass.isLightCover
                        ? const Color.fromRGBO(115, 115, 120, 0.85)
                        : const Color.fromRGBO(255, 255, 255, 0.25),
                    shape: BoxShape.circle,
                  ),
                  alignment: Alignment.center,
                  child: WindChimeIcon(
                    isPlaylist
                        ? WindChimeIconData.queue
                        : WindChimeIconData.folder,
                    size: 14,
                    color: Colors.white.withValues(alpha: 0.92),
                  ),
                ),
              const SizedBox(width: 12.5),
              Expanded(
                child: Text(
                  displayTitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w700,
                    color: glass.foregroundStrongColor,
                  ),
                ),
              ),
              Text(
                '${group.trackCount}',
                style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w600,
                  color: glass.foregroundMutedColor,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildFolderRow(FolderEntryDto folder, WindChimeGlassTheme glass) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 12.5),
      child: _FlatPressRow(
        height: 50,
        onTap: () => ref
            .read(shellNavigationProvider.notifier)
            .pushFolderPath(folder.path, folder.name),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10),
          child: Row(
            children: [
              Container(
                width: 28,
                height: 28,
                decoration: BoxDecoration(
                  color: glass.isLightCover
                      ? const Color.fromRGBO(115, 115, 120, 0.85)
                      : const Color.fromRGBO(255, 255, 255, 0.25),
                  shape: BoxShape.circle,
                ),
                alignment: Alignment.center,
                child: WindChimeIcon(
                  WindChimeIconData.folder,
                  size: 14,
                  color: Colors.white.withValues(alpha: 0.92),
                ),
              ),
              const SizedBox(width: 12.5),
              Expanded(
                child: Text(
                  folder.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w700,
                    color: glass.foregroundStrongColor,
                  ),
                ),
              ),
              Text(
                '${folder.trackCount}',
                style: TextStyle(
                  fontSize: 11.5,
                  color: glass.foregroundMutedColor,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildFolderPlaylistRow(
    FolderPlaylistDto playlist,
    WindChimeGlassTheme glass,
  ) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 12.5),
      child: _FlatPressRow(
        height: 50,
        onTap: () => ref
            .read(shellNavigationProvider.notifier)
            .pushLibraryGroup(
              LibraryTabId.playlists,
              playlist.playlistId.toString(),
              playlist.name,
            ),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10),
          child: Row(
            children: [
              Container(
                width: 28,
                height: 28,
                decoration: BoxDecoration(
                  color: glass.isLightCover
                      ? const Color.fromRGBO(115, 115, 120, 0.85)
                      : const Color.fromRGBO(255, 255, 255, 0.25),
                  shape: BoxShape.circle,
                ),
                alignment: Alignment.center,
                child: WindChimeIcon(
                  WindChimeIconData.queue,
                  size: 14,
                  color: Colors.white.withValues(alpha: 0.92),
                ),
              ),
              const SizedBox(width: 12.5),
              Expanded(
                child: Text(
                  playlist.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w700,
                    color: glass.foregroundStrongColor,
                  ),
                ),
              ),
              Text(
                '${playlist.trackCount}',
                style: TextStyle(
                  fontSize: 11.5,
                  color: glass.foregroundMutedColor,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Individual `.choice_bar_item` with tactile `scale(0.95)` (`200ms ease`) press bounce
/// and pure `active_color` (`300ms ease`) highlight (`choice_bar.css:67-93`).
class _ChoiceTabItem extends StatefulWidget {
  const _ChoiceTabItem({
    required this.label,
    required this.selected,
    required this.glass,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final WindChimeGlassTheme glass;
  final VoidCallback onTap;

  @override
  State<_ChoiceTabItem> createState() => _ChoiceTabItemState();
}

class _ChoiceTabItemState extends State<_ChoiceTabItem> {
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    final targetColor = widget.selected
        ? widget.glass.accentColor
        : widget.glass.foregroundStrongColor;

    return Center(
      child: Listener(
        behavior: HitTestBehavior.opaque,
        onPointerDown: (_) => setState(() => _pressed = true),
        onPointerUp: (_) => setState(() => _pressed = false),
        onPointerCancel: (_) => setState(() => _pressed = false),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.onTap,
          child: AnimatedScale(
            scale: _pressed ? WindChimeMotion.scaleContainerPress : 1.0,
            duration: const Duration(milliseconds: 200),
            curve: Curves.ease,
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 200),
              curve: Curves.ease,
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(20),
                color: widget.selected
                    ? widget.glass.activeChipSurfaceColor
                    : Colors.transparent,
              ),
              child: TweenAnimationBuilder<Color?>(
                tween: ColorTween(end: targetColor),
                duration: WindChimeMotion.standard,
                curve: Curves.ease,
                builder: (_, color, _) => Text(
                  widget.label,
                  style: TextStyle(
                    fontSize: 14.2,
                    fontWeight: FontWeight.w600,
                    color: color ?? targetColor,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Lightweight borderless press-scaled row (`scale(0.95)`, `250ms jelly`) for Library
/// folders, playlists, and groups — zero per-row glass box overhead!
class _FlatPressRow extends StatefulWidget {
  const _FlatPressRow({
    required this.height,
    required this.onTap,
    required this.child,
  });

  final double height;
  final VoidCallback onTap;
  final Widget child;

  @override
  State<_FlatPressRow> createState() => _FlatPressRowState();
}

class _FlatPressRowState extends State<_FlatPressRow> {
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
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: widget.onTap,
      child: Listener(
        onPointerDown: _onDown,
        onPointerMove: _onMove,
        onPointerUp: (_) => _clear(),
        onPointerCancel: (_) => _clear(),
        child: AnimatedScale(
          scale: _pressed ? WindChimeMotion.scaleContainerPress : 1.0,
          duration: WindChimeMotion.medium,
          curve: WindChimeMotion.jelly,
          child: SizedBox(height: widget.height, child: widget.child),
        ),
      ),
    );
  }
}

/// 1:1 original `ref2_all_songs.png` & `get_all_songs.js` Flat 62px Track Row:
/// - **NO glass border around individual track rows** (120fps scrolling!).
/// - `31×31` cover (`25%` radius + `0 4px 8px` shadow), `13px w700` title, `10px w400` artist,
///   3-line right-aligned neutral micro-specs (`48khz / 24bit / 1490.4kbps`), and an isolated
///   `28×28` circular `.box_color` 3-dot detail button (`scale(0.85)` suppressing parent scale).
class _LibraryTrackRow extends StatefulWidget {
  const _LibraryTrackRow({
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
  State<_LibraryTrackRow> createState() => _LibraryTrackRowState();
}

class _LibraryTrackRowState extends State<_LibraryTrackRow> {
  bool _rowPressed = false;
  Offset? _downPos;

  void _onDown(PointerDownEvent e) {
    final scrollPos = Scrollable.maybeOf(context)?.position;
    if (scrollPos != null && scrollPos.isScrollingNotifier.value) {
      _downPos = null;
      return;
    }
    _downPos = e.position;
    if (!_rowPressed) setState(() => _rowPressed = true);
  }

  void _onMove(PointerMoveEvent e) {
    if (_downPos != null && (e.position - _downPos!).distance > 8.0) {
      _downPos = null;
      if (_rowPressed) setState(() => _rowPressed = false);
    }
  }

  void _clear() {
    _downPos = null;
    if (_rowPressed) setState(() => _rowPressed = false);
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

    return Padding(
      padding: const EdgeInsets.only(bottom: 3),
      child: AnimatedScale(
        scale: _rowPressed ? WindChimeMotion.scaleContainerPress : 1.0,
        duration: WindChimeMotion.medium,
        curve: WindChimeMotion.jelly,
        child: SizedBox(
          height: 62,
          child: Row(
            children: [
              // Main play hit area (isolated from right circular 3-dot button!)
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
                          Container(
                            decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(8),
                              boxShadow: WindChimeGlassTheme.coverThumbShadows,
                            ),
                            child: WindChimeCoverImage(
                              coverPath: widget.track.thumbCoverPath,
                              size: 32,
                              borderRadius: BorderRadius.circular(8),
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
                                    fontSize: 13.2,
                                    fontWeight: FontWeight.w700,
                                    height: 1.15,
                                    color: glass.foregroundStrongColor,
                                  ),
                                ),
                                const SizedBox(height: 1.5),
                                Text(
                                  widget.artistLabel,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 10,
                                    height: 1.15,
                                    color: glass.foregroundColor,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(width: 6),
                          // 3-line right-aligned neutral audio specs (`ref2_all_songs.png`)
                          Column(
                            mainAxisAlignment: MainAxisAlignment.center,
                            crossAxisAlignment: CrossAxisAlignment.end,
                            children: [
                              _microSpec(specs.line1, glass.foregroundColor),
                              _microSpec(specs.line2, glass.foregroundColor),
                              _microSpec(specs.line3, glass.foregroundColor),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),

              // Isolated `28×28` circular glass 3-dot button (`ref2_all_songs.png`, `.box_color`)
              Padding(
                padding: const EdgeInsets.only(right: 4),
                child: WindChimeTactileButton(
                  useGlassContainer: true,
                  width: 30,
                  height: 30,
                  minTouchSize: 36,
                  circularHitTest: true,
                  borderRadius: BorderRadius.circular(15),
                  pressedScale: WindChimeMotion.scaleIconPress,
                  semanticLabel: widget.detailSemanticLabel,
                  onTap: widget.onTapDetail,
                  builder: (_, fg, _) => Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      _tinyDot(fg),
                      const SizedBox(height: 2.5),
                      _tinyDot(fg),
                      const SizedBox(height: 2.5),
                      _tinyDot(fg),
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

  Widget _tinyDot(Color color) {
    return Container(
      width: 2.8,
      height: 2.8,
      decoration: BoxDecoration(color: color, shape: BoxShape.circle),
    );
  }

  Widget _microSpec(String text, Color color) {
    return Text(
      text,
      style: TextStyle(
        fontSize: 8.2,
        height: 1.18,
        fontWeight: FontWeight.w500,
        color: color,
        fontFeatures: const [FontFeature.tabularFigures()],
      ),
    );
  }
}
