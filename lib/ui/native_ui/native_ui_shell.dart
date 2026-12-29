import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:windchime/core/l10n/windchime_l10n.dart';
import 'package:windchime/core/platform/platform_bridge.dart';
import 'package:windchime/core/platform/windchime_haptics.dart';
import 'package:windchime/core/state/navigation_state.dart';
import 'package:windchime/core/state/windchime_state.dart';
import 'package:windchime/src/rust/api/commands/playback.dart' as rust_pb;
import 'package:windchime/src/rust/api/dto.dart';
import 'package:windchime/ui/fluid_ui/theme/windchime_motion.dart';
import 'package:windchime/ui/native_ui/native_ui_theme.dart';
import 'package:windchime/ui/native_ui/pages/native_library_page.dart';
import 'package:windchime/ui/native_ui/pages/native_player_page.dart';
import 'package:windchime/ui/native_ui/pages/native_queue_page.dart';
import 'package:windchime/ui/native_ui/pages/native_settings_page.dart';

/// Root 4-section Android-native Material 3 Shell for `native_ui` (简约 — W51):
///
/// - Pure `#000000` black canvas, official Android Material 3 `NavigationBar`.
/// - Settings sub-page transitions happen strictly inside [NativeSettingsPage];
///   bottom Mini Now-Playing bar & NavigationBar NEVER hide or move when navigating
///   Settings subpages! (简约 #4)
/// - Mini Now-Playing bar supports:
///   1. Relative horizontal drag on the top progress bar to scrub position smoothly (简约 #1).
///   2. Unified horizontal swipe of `(Cover + Title/Artist + Play/Pause)` as one unit to
///      preview & switch prev/next tracks — Next button removed (简约 #2).
class WindChimeNativeShellPage extends ConsumerStatefulWidget {
  const WindChimeNativeShellPage({super.key, this.autoStartEngine = true});

  final bool autoStartEngine;

  @override
  ConsumerState<WindChimeNativeShellPage> createState() =>
      _WindChimeNativeShellPageState();
}

class _WindChimeNativeShellPageState
    extends ConsumerState<WindChimeNativeShellPage> {
  late final PageController _pageController;
  int _lastAnimatedPage = ShellPageIndex.player;

  @override
  void initState() {
    super.initState();
    final initial = ref.read(shellNavigationProvider).activePage;
    _lastAnimatedPage = initial;
    _pageController = PageController(initialPage: initial);
    if (widget.autoStartEngine) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          unawaited(ref.read(engineControllerProvider).start());
        }
      });
    }
  }

  @override
  void dispose() {
    _pageController.dispose();
    super.dispose();
  }

  void _animateToPage(int page) {
    if (_lastAnimatedPage == page) return;
    _lastAnimatedPage = page;
    if (_pageController.hasClients) {
      unawaited(
        _pageController.animateToPage(
          page,
          duration: const Duration(milliseconds: 200),
          curve: Curves.easeOutCubic,
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    if (widget.autoStartEngine) {
      final readyOrErrored = ref.watch(
        engineBootstrapProvider.select((s) => s.ready || s.error != null),
      );
      if (!readyOrErrored) {
        return const Scaffold(
          backgroundColor: NativeUiColors.background,
          body: SizedBox.expand(),
        );
      }
    }

    ref.listen<int>(
      shellNavigationProvider.select((s) => s.activePage),
      (_, nextPage) => _animateToPage(nextPage),
    );

    final activePage = ref.watch(
      shellNavigationProvider.select((s) => s.activePage),
    );
    final l10n = ref.watch(windChimeL10nProvider);

    // Strictly stay visible across Queue, Library, AND all Settings sub-pages (简约 #4)!
    final bool showMiniBar = activePage != ShellPageIndex.player;

    final overlayStyle = SystemUiOverlayStyle.light.copyWith(
      statusBarColor: Colors.transparent,
      systemNavigationBarColor: NativeUiColors.surface,
      systemNavigationBarIconBrightness: Brightness.light,
    );

    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: overlayStyle,
      child: PopScope(
        canPop: false,
        onPopInvokedWithResult: (didPop, _) {
          if (didPop) return;
          final consumed = ref
              .read(shellNavigationProvider.notifier)
              .consumeBack(consumeLyricsOnBack: false);
          if (!consumed) {
            unawaited(WindChimePlatformBridge.instance.moveToBackground());
          }
        },
        child: Scaffold(
          backgroundColor: NativeUiColors.background,
          body: Stack(
            fit: StackFit.expand,
            children: [
              PageView(
                controller: _pageController,
                physics: const NeverScrollableScrollPhysics(),
                children: const [
                  NativeQueuePage(),
                  NativePlayerPage(),
                  NativeLibraryPage(),
                  NativeSettingsPage(),
                ],
              ),
              const _NativeToastBanner(),
            ],
          ),
          bottomNavigationBar: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              AnimatedSwitcher(
                duration: const Duration(milliseconds: 180),
                switchInCurve: Curves.easeOut,
                switchOutCurve: Curves.easeIn,
                transitionBuilder: (child, anim) => SizeTransition(
                  sizeFactor: anim,
                  alignment: Alignment.topCenter,
                  child: FadeTransition(opacity: anim, child: child),
                ),
                child: showMiniBar
                    ? const _NativeMiniNowPlayingBar(
                        key: ValueKey<String>('native_mini_bar'),
                      )
                    : const SizedBox.shrink(
                        key: ValueKey<String>('native_mini_bar_hidden'),
                      ),
              ),
              const Divider(
                height: 1,
                thickness: 0.8,
                color: NativeUiColors.divider,
              ),
              NavigationBar(
                key: const ValueKey<String>('native_bottom_nav'),
                selectedIndex: activePage,
                onDestinationSelected: (idx) {
                  WindChimeHaptics.tap();
                  ref.read(shellNavigationProvider.notifier).setPage(idx);
                },
                destinations: [
                  NavigationDestination(
                    icon: const Icon(Icons.queue_music_outlined),
                    selectedIcon: const Icon(Icons.queue_music_rounded),
                    label: l10n.isEn ? 'Queue' : '列表',
                  ),
                  NavigationDestination(
                    icon: const Icon(Icons.play_circle_outline_rounded),
                    selectedIcon: const Icon(Icons.play_circle_rounded),
                    label: l10n.navPlayer,
                  ),
                  NavigationDestination(
                    icon: const Icon(Icons.folder_outlined),
                    selectedIcon: const Icon(Icons.folder_rounded),
                    label: l10n.libraryHeaderTitle,
                  ),
                  NavigationDestination(
                    icon: const Icon(Icons.settings_outlined),
                    selectedIcon: const Icon(Icons.settings_rounded),
                    label: l10n.navSettings,
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Interactive Material 3 Mini Now-Playing bar (简约 #1 & #2):
///
/// - Top progress strip supports relative horizontal drag to scrub position smoothly.
/// - Unified body `(Cover + Title/Artist + Play/Pause)` — Next button removed — slides
///   as one cohesive unit horizontally to switch previous/next tracks!
class _NativeMiniNowPlayingBar extends ConsumerStatefulWidget {
  const _NativeMiniNowPlayingBar({super.key});

  @override
  ConsumerState<_NativeMiniNowPlayingBar> createState() =>
      _NativeMiniNowPlayingBarState();
}

class _NativeMiniRowSnap {
  const _NativeMiniRowSnap({
    required this.trackId,
    required this.cover,
    required this.title,
    required this.artist,
    required this.isPlaying,
  });

  final int? trackId;
  final String? cover;
  final String title;
  final String artist;
  final bool isPlaying;
}

class _NativeMiniNowPlayingBarState
    extends ConsumerState<_NativeMiniNowPlayingBar>
    with SingleTickerProviderStateMixin {
  late final AnimationController _slideCtrl;
  Animation<double>? _slideAnim;
  double _slideDx = 0.0;
  double _barWidth = 360.0;
  bool _draggingTrack = false;
  bool _crossedThreshold = false;

  // Atomic frozen snapshots eliminating old<->new track flicker during & after swipe (简约 #2)
  _NativeMiniRowSnap? _frozenOutgoing;
  _NativeMiniRowSnap? _frozenIncoming;
  int _frozenDir = 0; // +1 = swiped left for next, -1 = swiped right for prev
  bool _holdingIncomingUntilSync = false;
  Timer? _handoffSafetyTimer;

  // Progress bar relative scrub state (简约 #1)
  bool _scrubbingProgress = false;
  int _scrubStartMs = 0;
  int _scrubPreviewMs = 0;
  int _scrubDurationMs = 0;

  @override
  void initState() {
    super.initState();
    _slideCtrl = AnimationController(vsync: this)
      ..addListener(() {
        final anim = _slideAnim;
        if (anim != null && mounted) {
          setState(() => _slideDx = anim.value);
        }
      });
  }

  @override
  void dispose() {
    _handoffSafetyTimer?.cancel();
    _slideCtrl.dispose();
    super.dispose();
  }

  void _clearFrozenHandoff() {
    _handoffSafetyTimer?.cancel();
    _frozenOutgoing = null;
    _frozenIncoming = null;
    _frozenDir = 0;
    _holdingIncomingUntilSync = false;
    _slideDx = 0.0;
  }

  String _resolveNeighborArtist(
    bool isNext,
    MiniTrackPreviewDto? preview,
    WindChimeL10n l10n,
  ) {
    if (preview == null) return '';
    final q = ref.read(queueProvider);
    final cur = q.currentIndex;
    if (cur != null && q.totalCount > 1) {
      final candidateIdx = isNext
          ? (cur + 1 < q.totalCount ? cur + 1 : 0)
          : (cur - 1 >= 0 ? cur - 1 : q.totalCount - 1);
      final item = q.loadedItems[candidateIdx];
      if (item != null && item.trackId == preview.trackId) {
        return l10n.localizeArtist(item.artistDisplay);
      }
      for (final entry in q.loadedItems.values) {
        if (entry.trackId == preview.trackId) {
          return l10n.localizeArtist(entry.artistDisplay);
        }
      }
    }
    return '';
  }

  void _animateSlideTo(double target, {VoidCallback? onComplete}) {
    _slideCtrl.stop();
    _slideCtrl.duration = const Duration(milliseconds: 220);
    _slideAnim = Tween<double>(begin: _slideDx, end: target).animate(
      CurvedAnimation(parent: _slideCtrl, curve: Curves.easeOutCubic),
    );
    _slideCtrl.forward(from: 0.0).then((_) {
      if (mounted) onComplete?.call();
    });
  }

  void _onTrackDragStart(DragStartDetails _) {
    _slideCtrl.stop();
    if (_holdingIncomingUntilSync || _frozenOutgoing != null) {
      setState(_clearFrozenHandoff);
    }
    _draggingTrack = true;
    _crossedThreshold = false;
  }

  void _onTrackDragUpdate(
    DragUpdateDetails d,
    MiniTrackPreviewDto? prev,
    MiniTrackPreviewDto? next,
  ) {
    final raw = _slideDx + d.delta.dx;
    final hasNeighbor = raw < 0 ? next != null : prev != null;
    final nextDx = hasNeighbor
        ? raw.clamp(-_barWidth, _barWidth)
        : (raw * 0.25).clamp(-36.0, 36.0);
    final crossed = hasNeighbor && nextDx.abs() >= 54.0;
    if (crossed != _crossedThreshold) {
      _crossedThreshold = crossed;
      if (crossed) WindChimeHaptics.tick();
    }
    setState(() => _slideDx = nextDx);
  }

  void _onTrackDragEnd(
    DragEndDetails d,
    MiniTrackPreviewDto? prev,
    MiniTrackPreviewDto? next,
    _NativeMiniRowSnap liveCurrent,
    WindChimeL10n l10n,
  ) {
    _draggingTrack = false;
    final vx = d.velocity.pixelsPerSecond.dx;
    final goNext = _slideDx < 0;
    final neighbor = goNext ? next : prev;
    final passed =
        neighbor != null &&
        (_slideDx.abs() >= 54.0 ||
            (_slideDx.abs() >= 20.0 && (goNext ? vx <= -280.0 : vx >= 280.0)));

    if (passed) {
      WindChimeHaptics.impact();
      final incomingSnap = _NativeMiniRowSnap(
        trackId: neighbor.trackId,
        cover: neighbor.thumbCoverPath,
        title: neighbor.title,
        artist: _resolveNeighborArtist(goNext, neighbor, l10n),
        isPlaying: true,
      );
      setState(() {
        _frozenOutgoing = liveCurrent;
        _frozenIncoming = incomingSnap;
        _frozenDir = goNext ? 1 : -1;
        _holdingIncomingUntilSync = false;
      });
      ref
          .read(playbackProvider.notifier)
          .hintTrackSwitchDirection(goNext ? 1 : -1);
      if (goNext) {
        unawaited(rust_pb.nextTrack());
      } else {
        unawaited(rust_pb.prevTrack());
      }
      _animateSlideTo(
        goNext ? -_barWidth : _barWidth,
        onComplete: () {
          if (!mounted) return;
          final currentLiveId = ref.read(playbackProvider).track?.id;
          if (_frozenOutgoing != null &&
              currentLiveId != _frozenOutgoing!.trackId) {
            // Rust already switched cleanly during the slide -> hand off immediately!
            setState(_clearFrozenHandoff);
          } else {
            // Hold incoming snapshot at left=0 until Rust emits the new track (zero flash!)
            setState(() {
              _holdingIncomingUntilSync = true;
              _slideDx = 0.0;
            });
            _handoffSafetyTimer?.cancel();
            _handoffSafetyTimer = Timer(const Duration(milliseconds: 700), () {
              if (mounted && _holdingIncomingUntilSync) {
                setState(_clearFrozenHandoff);
              }
            });
          }
        },
      );
    } else {
      _animateSlideTo(0.0);
    }
  }

  @override
  Widget build(BuildContext context) {
    final track = ref.watch(playbackProvider.select((s) => s.track));
    final isPlaying = ref.watch(playbackProvider.select((s) => s.isPlaying));
    final thumbPath = ref.watch(
      playbackProvider.select((s) => s.activeThumbCoverPath),
    );
    final prevTrack = ref.watch(playbackProvider.select((s) => s.prevTrack));
    final nextTrack = ref.watch(playbackProvider.select((s) => s.nextTrack));
    final l10n = ref.watch(windChimeL10nProvider);
    final accent = Theme.of(context).colorScheme.primary;

    final title = track?.title ?? l10n.unknownTrack;
    final artist = track != null
        ? l10n.localizeArtist(track.artistDisplay)
        : l10n.unknownArtist;

    // Seamless handoff once Rust delivers the switched track while holding incoming snapshot!
    if (_holdingIncomingUntilSync &&
        _frozenOutgoing != null &&
        track?.id != _frozenOutgoing!.trackId) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _holdingIncomingUntilSync) {
          setState(_clearFrozenHandoff);
        }
      });
    }

    final liveCurrent = _NativeMiniRowSnap(
      trackId: track?.id,
      cover: thumbPath,
      title: title,
      artist: artist,
      isPlaying: isPlaying,
    );
    final bool animatingFrozenSwitch =
        _frozenOutgoing != null &&
        _frozenIncoming != null &&
        !_holdingIncomingUntilSync;
    final _NativeMiniRowSnap centerRow = _holdingIncomingUntilSync &&
            _frozenIncoming != null
        ? _frozenIncoming!
        : (animatingFrozenSwitch ? _frozenOutgoing! : liveCurrent);

    Widget buildTrackRow({
      required String? cover,
      required String rowTitle,
      required String rowArtist,
      required bool showPlayingIcon,
      required bool interactivePlay,
    }) {
      return SizedBox(
        height: 58,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: Row(
            children: [
              NativeCoverArt(
                coverPath: cover,
                size: 42,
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
                      rowTitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w600,
                        color: NativeUiColors.textPrimary,
                      ),
                    ),
                    if (rowArtist.isNotEmpty) ...[
                      const SizedBox(height: 1.5),
                      Text(
                        rowArtist,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 11.5,
                          color: NativeUiColors.textSecondary,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              IconButton(
                visualDensity: VisualDensity.compact,
                tooltip: showPlayingIcon ? l10n.pause : l10n.play,
                onPressed: (!interactivePlay || track == null)
                    ? null
                    : () {
                        WindChimeHaptics.impact();
                        unawaited(rust_pb.togglePlayPause());
                      },
                icon: Icon(
                  showPlayingIcon
                      ? Icons.pause_rounded
                      : Icons.play_arrow_rounded,
                  color: NativeUiColors.textPrimary,
                  size: 28,
                ),
              ),
            ],
          ),
        ),
      );
    }

    return Material(
      color: NativeUiColors.surfaceElevated,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final w = math.max(120.0, constraints.maxWidth);
          _barWidth = w;
          return Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              // Top Progress Strip supporting relative horizontal drag scrub (简约 #1)!
              GestureDetector(
                key: const ValueKey<String>('native_mini_progress_drag'),
                behavior: HitTestBehavior.opaque,
                onHorizontalDragStart: (_) {
                  final pos = ref.read(playbackPositionProvider);
                  final fallbackDur = ref.read(playbackProvider).durationMs;
                  final dur = pos.durationMs > 0 ? pos.durationMs : fallbackDur;
                  if (dur <= 0) return;
                  WindChimeHaptics.tick();
                  setState(() {
                    _scrubbingProgress = true;
                    _scrubStartMs = pos.positionMs;
                    _scrubPreviewMs = pos.positionMs;
                    _scrubDurationMs = dur;
                  });
                  ref
                      .read(playbackPositionProvider.notifier)
                      .setScrubbing(true, previewPositionMs: pos.positionMs);
                },
                onHorizontalDragUpdate: (d) {
                  if (!_scrubbingProgress || _scrubDurationMs <= 0) return;
                  final deltaMs = (d.delta.dx / w * _scrubDurationMs).round();
                  final nextMs = (_scrubPreviewMs + deltaMs).clamp(
                    0,
                    _scrubDurationMs,
                  );
                  setState(() => _scrubPreviewMs = nextMs);
                  ref
                      .read(playbackPositionProvider.notifier)
                      .setScrubbing(true, previewPositionMs: nextMs);
                },
                onHorizontalDragEnd: (_) {
                  if (!_scrubbingProgress) return;
                  final target = _scrubPreviewMs;
                  setState(() => _scrubbingProgress = false);
                  ref
                      .read(playbackPositionProvider.notifier)
                      .setScrubbing(false);
                  unawaited(
                    ref.read(engineControllerProvider).seekAndSync(target),
                  );
                },
                onHorizontalDragCancel: () {
                  if (!_scrubbingProgress) return;
                  setState(() => _scrubbingProgress = false);
                  ref
                      .read(playbackPositionProvider.notifier)
                      .setScrubbing(false);
                  ref
                      .read(playbackPositionProvider.notifier)
                      .setScrubbing(false, previewPositionMs: _scrubStartMs);
                },
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (_scrubbingProgress)
                      Container(
                        width: double.infinity,
                        padding: const EdgeInsets.symmetric(vertical: 3),
                        color: NativeUiColors.surface,
                        alignment: Alignment.center,
                        child: Text(
                          '${formatDurationMs(_scrubPreviewMs)} / ${formatDurationMs(_scrubDurationMs)}',
                          style: TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w600,
                            color: accent,
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                        ),
                      ),
                    SizedBox(
                      height: 10,
                      child: Align(
                        alignment: Alignment.topCenter,
                        child: _NativeMiniProgressLine(
                          overrideRatio:
                              (_scrubbingProgress && _scrubDurationMs > 0)
                              ? (_scrubPreviewMs / _scrubDurationMs).clamp(
                                  0.0,
                                  1.0,
                                )
                              : null,
                          thick: _scrubbingProgress,
                        ),
                      ),
                    ),
                  ],
                ),
              ),

              // Unified draggable Cover + Title + Play/Pause body (Next button removed — 简约 #2!)
              GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () {
                  if (_draggingTrack) return;
                  WindChimeHaptics.tap();
                  ref
                      .read(shellNavigationProvider.notifier)
                      .setPage(ShellPageIndex.player);
                },
                onHorizontalDragStart: _onTrackDragStart,
                onHorizontalDragUpdate: (d) =>
                    _onTrackDragUpdate(d, prevTrack, nextTrack),
                onHorizontalDragEnd: (d) => _onTrackDragEnd(
                  d,
                  prevTrack,
                  nextTrack,
                  liveCurrent,
                  l10n,
                ),
                onHorizontalDragCancel: () {
                  _draggingTrack = false;
                  _animateSlideTo(0.0);
                },
                child: SizedBox(
                  height: 58,
                  width: w,
                  child: ClipRect(
                    child: Stack(
                      clipBehavior: Clip.none,
                      children: [
                        if (animatingFrozenSwitch && _frozenDir < 0)
                          Positioned(
                            left: _slideDx - w,
                            top: 0,
                            width: w,
                            height: 58,
                            child: buildTrackRow(
                              cover: _frozenIncoming!.cover,
                              rowTitle: _frozenIncoming!.title,
                              rowArtist: _frozenIncoming!.artist,
                              showPlayingIcon: _frozenIncoming!.isPlaying,
                              interactivePlay: false,
                            ),
                          )
                        else if (!animatingFrozenSwitch &&
                            _slideDx > 0.5 &&
                            prevTrack != null)
                          Positioned(
                            left: _slideDx - w,
                            top: 0,
                            width: w,
                            height: 58,
                            child: buildTrackRow(
                              cover: prevTrack.thumbCoverPath,
                              rowTitle: prevTrack.title,
                              rowArtist: _resolveNeighborArtist(
                                false,
                                prevTrack,
                                l10n,
                              ),
                              showPlayingIcon: isPlaying,
                              interactivePlay: false,
                            ),
                          ),
                        if (animatingFrozenSwitch && _frozenDir > 0)
                          Positioned(
                            left: _slideDx + w,
                            top: 0,
                            width: w,
                            height: 58,
                            child: buildTrackRow(
                              cover: _frozenIncoming!.cover,
                              rowTitle: _frozenIncoming!.title,
                              rowArtist: _frozenIncoming!.artist,
                              showPlayingIcon: _frozenIncoming!.isPlaying,
                              interactivePlay: false,
                            ),
                          )
                        else if (!animatingFrozenSwitch &&
                            _slideDx < -0.5 &&
                            nextTrack != null)
                          Positioned(
                            left: _slideDx + w,
                            top: 0,
                            width: w,
                            height: 58,
                            child: buildTrackRow(
                              cover: nextTrack.thumbCoverPath,
                              rowTitle: nextTrack.title,
                              rowArtist: _resolveNeighborArtist(
                                true,
                                nextTrack,
                                l10n,
                              ),
                              showPlayingIcon: isPlaying,
                              interactivePlay: false,
                            ),
                          ),
                        Positioned(
                          left: _slideDx,
                          top: 0,
                          width: w,
                          height: 58,
                          child: buildTrackRow(
                            cover: centerRow.cover,
                            rowTitle: centerRow.title,
                            rowArtist: centerRow.artist,
                            showPlayingIcon: centerRow.isPlaying,
                            interactivePlay: !_holdingIncomingUntilSync &&
                                !animatingFrozenSwitch,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

class _NativeMiniProgressLine extends ConsumerWidget {
  const _NativeMiniProgressLine({this.overrideRatio, this.thick = false});

  final double? overrideRatio;
  final bool thick;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final pos = ref.watch(playbackPositionProvider);
    final fallbackDur = ref.watch(playbackProvider.select((s) => s.durationMs));
    final dur = pos.durationMs > 0 ? pos.durationMs : fallbackDur;
    final ratio =
        overrideRatio ?? (dur > 0 ? (pos.positionMs / dur).clamp(0.0, 1.0) : 0.0);
    final accent = Theme.of(context).colorScheme.primary;
    final h = thick ? 4.0 : 2.5;

    return SizedBox(
      height: h,
      width: double.infinity,
      child: LinearProgressIndicator(
        value: ratio,
        minHeight: h,
        backgroundColor: NativeUiColors.divider,
        valueColor: AlwaysStoppedAnimation<Color>(accent),
      ),
    );
  }
}

class _NativeToastBanner extends ConsumerWidget {
  const _NativeToastBanner();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final toast = ref.watch(toastProvider);
    final topPad = MediaQuery.paddingOf(context).top;

    return Positioned(
      top: topPad + 12,
      left: 24,
      right: 24,
      child: IgnorePointer(
        child: AnimatedSlide(
          offset: toast.visible ? Offset.zero : const Offset(0, -0.35),
          duration: const Duration(milliseconds: 180),
          curve: Curves.easeOutCubic,
          child: AnimatedOpacity(
            opacity: toast.visible ? 1.0 : 0.0,
            duration: const Duration(milliseconds: 160),
            child: Center(
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 9,
                ),
                decoration: BoxDecoration(
                  color: const Color(0xFFF5F5F5),
                  borderRadius: BorderRadius.circular(20),
                ),
                child: Text(
                  toast.message ?? '',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: Color(0xFF141414),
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
