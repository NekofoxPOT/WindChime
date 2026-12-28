import 'dart:async';
import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:windchime/core/platform/windchime_haptics.dart';
import 'package:windchime/core/state/navigation_state.dart';
import 'package:windchime/core/state/windchime_state.dart';
import 'package:windchime/ui/fluid_ui/theme/windchime_glass_theme.dart';
import 'package:windchime/core/l10n/windchime_l10n.dart';
import 'package:windchime/ui/fluid_ui/theme/windchime_motion.dart';
import 'package:windchime/ui/fluid_ui/widgets/capsule_progress_bar.dart';
import 'package:windchime/ui/fluid_ui/widgets/glass_container.dart';
import 'package:windchime/ui/fluid_ui/widgets/tactile_glass_button.dart';
import 'package:windchime/ui/fluid_ui/widgets/windchime_icons.dart';
import 'package:windchime/ui/fluid_ui/features/player/play_pause_morph_icon.dart';
import 'package:windchime/ui/fluid_ui/features/player/vinyl_cover_disc.dart';
import 'package:windchime/src/rust/api/commands/playback.dart' as rust_pb;
import 'package:windchime/src/rust/api/dto.dart';

/// 1:1 3-State Floating Liquid Glass Taskbar reproducing `taskbar.css`, `musicbar.css`,
/// and `bg_song_range.css` + W23 Live Neighbor Track Swipe Preview:
///
/// - `single` (50px): Page 1 Player — lower 4-icon `space-evenly` nav row.
/// - `doubleLayer` (105px): Page 0/2/3 — 50px Mini Player + 5px gap + 50px Nav bar.
/// - `hidden` (Settings Level-2/3 & Modals): Taskbar slides down `125px + bottomInset`
///   flush to viewport bottom (`300ms jelly`), water-drop lens trails `50ms` and slides
///   only `70px + bottomInset` (`300ms jelly`).
/// - Water-drop selector (`.taskbar_page_screen`): strictly ZERO `BackdropFilter` and
///   ZERO milky fill — pure transparent glass + 9-layer optical shadow.
/// - Mini-bar displays filename stem (`Artist - Title`), 3px double-capsule top progress bar,
///   smooth `300ms ease` progressive-blur fullscreen scrub overlay, AND interactive
///   horizontal swipe revealing live prev/next track cover + title previews!
class WindChimeFloatingTaskbar extends ConsumerStatefulWidget {
  const WindChimeFloatingTaskbar({
    super.key,
    required this.onSelectPage,
  });

  final ValueChanged<int> onSelectPage;

  @override
  ConsumerState<WindChimeFloatingTaskbar> createState() =>
      _WindChimeFloatingTaskbarState();
}

class _WindChimeFloatingTaskbarState
    extends ConsumerState<WindChimeFloatingTaskbar>
    with SingleTickerProviderStateMixin {
  // Bottom nav bar touchstart / drag lens state
  bool _navPressed = false;
  bool _lensFocused = false;
  Timer? _lensFocusTimer;
  int? _lastSnappedNavIndex;

  // 50ms delayed hidden state for the convex water-drop lens trail (`taskbar/js/function.js:93,100`)
  bool _lensHiddenDelayed = false;
  Timer? _lensDelayTimer;

  // Mini Player 3-in-1 compound gesture + live prev/next carousel
  bool _miniPressed = false;
  bool _miniDraggingSong = false;
  bool _miniFullscreenScrub = false;
  bool _scrubOverlayMounted = false;
  Timer? _scrubUnmountTimer;
  double _miniStartGlobalX = 0.0;
  int _scrubStartMs = 0;
  int _scrubPreviewMs = 0;
  int _scrubDurationMs = 0;
  Timer? _miniLongPressTimer;

  late final AnimationController _miniSlideController;
  Animation<double>? _miniSlideAnimation;
  double _miniSlotWidth = 280.0;
  double _miniSlideOffset = 0.0;
  double _miniBaseOffset = 0.0;
  double _miniLastPointerX = 0.0;
  int _miniLastPointerUs = 0;
  double _miniVelocityPxPerSec = 0.0;
  int _miniAnimToken = 0;
  bool _miniThresholdCrossed = false;
  bool _miniCommitting = false;
  String? _frozenCurrentTitle;
  String? _frozenCurrentCover;
  Object? _frozenCurrentTrackId;
  MiniTrackPreviewDto? _frozenPrevTrack;
  MiniTrackPreviewDto? _frozenNextTrack;
  MiniTrackPreviewDto? _optimisticTrack;
  Object? _optimisticSourceTrackId;
  Timer? _optimisticClearTimer;

  static const double _navIconSize = 25.0;
  static const double _switchThresholdPx = 36.0;
  static const double _quickFlickMinDx = 18.0;
  static const double _quickFlickVelocityPxPerSec = 220.0;

  static const List<WindChimeIconData> _navIcons = [
    WindChimeIconData.queue,
    WindChimeIconData.play,
    WindChimeIconData.folder,
    WindChimeIconData.settingsGear,
  ];

  @override
  void initState() {
    super.initState();
    _miniSlideController = AnimationController(vsync: this)
      ..addListener(() {
        final anim = _miniSlideAnimation;
        if (anim != null && mounted) {
          setState(() => _miniSlideOffset = anim.value);
        }
      });
  }

  @override
  void dispose() {
    _lensFocusTimer?.cancel();
    _lensDelayTimer?.cancel();
    _miniLongPressTimer?.cancel();
    _scrubUnmountTimer?.cancel();
    _optimisticClearTimer?.cancel();
    _miniSlideController.dispose();
    super.dispose();
  }

  void _syncLensHiddenDelay(bool shouldHide) {
    if (_lensHiddenDelayed == shouldHide && _lensDelayTimer == null) return;
    _lensDelayTimer?.cancel();
    _lensDelayTimer = Timer(WindChimeMotion.lensDelay, () {
      _lensDelayTimer = null;
      if (!mounted) return;
      setState(() => _lensHiddenDelayed = shouldHide);
    });
  }

  /// Exact `taskbar/js/function.js:17` `space-evenly` center X for icon `i` (`0..3`).
  double _spaceEvenlyIconCenterX(int index, double barWidth) {
    final gap = (barWidth - 4.0 * _navIconSize) / 5.0;
    return gap * (index + 1) + (index + 0.5) * _navIconSize;
  }

  int _indexForLocalDx(double dx, double barWidth) {
    if (barWidth <= 0) return 1;
    int best = 0;
    double bestDist = double.infinity;
    for (int i = 0; i < 4; i++) {
      final dist = (dx - _spaceEvenlyIconCenterX(i, barWidth)).abs();
      if (dist < bestDist) {
        bestDist = dist;
        best = i;
      }
    }
    return best;
  }

  void _handleNavPointerDown(Offset localPos, double barWidth) {
    final targetIndex = _indexForLocalDx(localPos.dx, barWidth);
    WindChimeHaptics.tap();
    setState(() {
      _navPressed = true;
      _lensFocused = false;
    });
    _lensFocusTimer?.cancel();
    _lensFocusTimer = Timer(const Duration(milliseconds: 100), () {
      if (!mounted || !_navPressed) return;
      setState(() => _lensFocused = true);
    });
    _snapToNavIndex(targetIndex, emitHaptic: false);
  }

  void _handleNavPointerMove(Offset localPos, double barWidth) {
    final targetIndex = _indexForLocalDx(localPos.dx, barWidth);
    _snapToNavIndex(targetIndex, emitHaptic: true);
  }

  void _handleNavPointerUp() {
    _lensFocusTimer?.cancel();
    setState(() {
      _navPressed = false;
      _lensFocused = false;
      _lastSnappedNavIndex = null;
    });
  }

  void _snapToNavIndex(int targetIndex, {required bool emitHaptic}) {
    final currentPage = ref.read(shellNavigationProvider).activePage;
    if (targetIndex == currentPage && targetIndex == _lastSnappedNavIndex) {
      return;
    }
    if (targetIndex != currentPage) {
      if (emitHaptic) {
        WindChimeHaptics.tap();
      }
      widget.onSelectPage(targetIndex);
    }
    _lastSnappedNavIndex = targetIndex;
  }

  // -------------------------------------------------------------------------
  // Mini Player 3-in-1 Compound Gesture + Live Prev/Next Swipe Preview
  // -------------------------------------------------------------------------

  String _miniLabelForPreview(MiniTrackPreviewDto preview, WindChimeL10n l10n) {
    final stem = stripAudioExtension(preview.fileName).trim();
    if (stem.isNotEmpty) return stem;
    final title = preview.title.trim();
    return title.isNotEmpty ? title : l10n.unknownTrack;
  }

  void _showScrubOverlay(int startMs, int durationMs) {
    _scrubUnmountTimer?.cancel();
    _scrubStartMs = startMs;
    _scrubPreviewMs = startMs;
    _scrubDurationMs = durationMs;
    setState(() {
      _scrubOverlayMounted = true;
      _miniFullscreenScrub = true;
    });
  }

  void _dismissScrubOverlayWithFade() {
    _scrubUnmountTimer?.cancel();
    setState(() => _miniFullscreenScrub = false);
    _scrubUnmountTimer = Timer(WindChimeMotion.standard, () {
      _scrubUnmountTimer = null;
      if (!mounted || _miniFullscreenScrub) return;
      setState(() => _scrubOverlayMounted = false);
    });
  }

  void _animateSlideOffset({
    required double to,
    required Duration duration,
    required Curve curve,
    VoidCallback? onComplete,
  }) {
    final token = ++_miniAnimToken;
    _miniSlideController.stop();
    _miniSlideController.duration = duration;
    _miniSlideAnimation = Tween<double>(begin: _miniSlideOffset, end: to)
        .animate(CurvedAnimation(parent: _miniSlideController, curve: curve));
    _miniSlideController.forward(from: 0.0).then<void>(
      (_) {
        // Strictly ignore cancelled/superseded animations so catching a rebound
        // mid-flight NEVER wipes freshly frozen prev/next tracks!
        if (mounted && token == _miniAnimToken) {
          onComplete?.call();
        }
      },
      onError: (_) {},
    );
  }

  void _onMiniPointerDown(PointerDownEvent event) {
    if (_miniCommitting) return;
    // Invalidate any in-flight rebound animation BEFORE stopping it so its completion
    // callback cannot fire later and clear `_frozenPrevTrack` / `_frozenNextTrack`.
    _miniAnimToken++;
    _miniSlideController.stop();

    final pos = ref.read(playbackPositionProvider);
    final pb = ref.read(playbackProvider);
    final l10n = ref.read(windChimeL10nProvider);
    final dur = pos.durationMs > 0 ? pos.durationMs : pb.durationMs;

    final caughtMidRebound = _miniSlideOffset.abs() > 1.0;
    _miniStartGlobalX = event.position.dx;
    _miniBaseOffset = caughtMidRebound ? _miniSlideOffset : 0.0;
    _miniLastPointerX = event.position.dx;
    _miniLastPointerUs = event.timeStamp.inMicroseconds;
    _miniVelocityPxPerSec = 0.0;
    _scrubStartMs = pos.positionMs;
    _scrubPreviewMs = pos.positionMs;
    _scrubDurationMs = dur;
    _miniThresholdCrossed = false;
    _frozenCurrentTitle = pb.miniBarTitleFor(l10n);
    _frozenCurrentCover = pb.activeThumbCoverPath;
    _frozenCurrentTrackId = pb.track?.id;
    _frozenPrevTrack = pb.prevTrack;
    _frozenNextTrack = pb.nextTrack;

    setState(() {
      _miniPressed = true;
      _miniDraggingSong = caughtMidRebound;
      if (!caughtMidRebound) {
        _miniSlideOffset = 0.0;
      }
    });

    _miniLongPressTimer?.cancel();
    if (!caughtMidRebound) {
      _miniLongPressTimer = Timer(const Duration(milliseconds: 500), () {
        if (!mounted || !_miniPressed || _miniDraggingSong) return;
        final latestPos = ref.read(playbackPositionProvider);
        final latestDur = latestPos.durationMs > 0
            ? latestPos.durationMs
            : ref.read(playbackProvider).durationMs;
        if (latestDur <= 0) return;
        WindChimeHaptics.heavy();
        ref
            .read(playbackPositionProvider.notifier)
            .setScrubbing(true, previewPositionMs: latestPos.positionMs);
        ref
            .read(shellNavigationProvider.notifier)
            .setFullscreenScrubActive(true);
        _showScrubOverlay(latestPos.positionMs, latestDur);
      });
    }
  }

  void _onMiniPointerMove(PointerMoveEvent event) {
    if (!_miniPressed) return;
    final rawDx = event.position.dx - _miniStartGlobalX;
    final nowUs = event.timeStamp.inMicroseconds;
    final dtUs = nowUs - _miniLastPointerUs;
    if (dtUs > 1000) {
      final instantV = (event.position.dx - _miniLastPointerX) / (dtUs / 1e6);
      _miniVelocityPxPerSec = _miniVelocityPxPerSec * 0.35 + instantV * 0.65;
      _miniLastPointerX = event.position.dx;
      _miniLastPointerUs = nowUs;
    }

    if (_miniFullscreenScrub) {
      final dur = _scrubDurationMs;
      if (dur > 0) {
        final deltaMs = (rawDx * (dur / 400.0)).round();
        final nextMs = (_scrubStartMs + deltaMs).clamp(0, dur);
        setState(() => _scrubPreviewMs = nextMs);
        ref
            .read(playbackPositionProvider.notifier)
            .setScrubbing(true, previewPositionMs: nextMs);
      }
      return;
    }

    // 10px deadzone cancels 500ms long-press timer and enters stacked swipe drag
    if (!_miniDraggingSong && rawDx.abs() > 10.0) {
      _miniLongPressTimer?.cancel();
      _miniDraggingSong = true;
    }
    if (_miniDraggingSong) {
      final combinedDx = _miniBaseOffset + rawDx;
      final bool hasNeighbor = combinedDx < 0
          ? _frozenNextTrack != null
          : _frozenPrevTrack != null;
      final double nextOffset;
      if (hasNeighbor) {
        nextOffset = combinedDx.clamp(-_miniSlotWidth, _miniSlotWidth);
        if (!_miniThresholdCrossed && nextOffset.abs() >= _switchThresholdPx) {
          _miniThresholdCrossed = true;
          WindChimeHaptics.tick();
        } else if (_miniThresholdCrossed &&
            nextOffset.abs() < _switchThresholdPx - 5.0) {
          _miniThresholdCrossed = false;
        }
      } else {
        // Gentle rubber-band resistance when there is no adjacent song in this direction
        nextOffset = (combinedDx * 0.28).clamp(-32.0, 32.0);
      }
      setState(() => _miniSlideOffset = nextOffset);
    }
  }

  Future<void> _onMiniPointerUp(PointerUpEvent event) async {
    _miniLongPressTimer?.cancel();
    if (!_miniPressed) return;

    final wasFullscreenScrub = _miniFullscreenScrub;
    final wasDraggingSong = _miniDraggingSong;
    final currentOffset = _miniSlideOffset;
    final releaseVelocity = _miniVelocityPxPerSec;

    setState(() {
      _miniPressed = false;
      _miniDraggingSong = false;
    });

    if (wasFullscreenScrub) {
      _dismissScrubOverlayWithFade();
      ref.read(shellNavigationProvider.notifier).setFullscreenScrubActive(false);
      await ref.read(engineControllerProvider).seekAndSync(_scrubPreviewMs);
      return;
    }

    if (wasDraggingSong) {
      final bool goNext = currentOffset < 0;
      final MiniTrackPreviewDto? neighbor = goNext
          ? _frozenNextTrack
          : _frozenPrevTrack;
      final double sameDirVelocity = goNext
          ? -releaseVelocity
          : releaseVelocity;
      final bool passedDistance = currentOffset.abs() >= _switchThresholdPx;
      final bool passedQuickFlick =
          currentOffset.abs() >= _quickFlickMinDx &&
          sameDirVelocity >= _quickFlickVelocityPxPerSec;
      if ((passedDistance || passedQuickFlick) &&
          neighbor != null &&
          _frozenCurrentTrackId != null) {
        _commitCarouselSwitch(goNext: goNext, targetPreview: neighbor);
      } else {
        // Spring cleanly back to center
        _animateSlideOffset(
          to: 0.0,
          duration: WindChimeMotion.standard,
          curve: WindChimeMotion.jelly,
          onComplete: () {
            if (!mounted) return;
            setState(() {
              _miniSlideOffset = 0.0;
              _miniBaseOffset = 0.0;
              _frozenPrevTrack = null;
              _frozenNextTrack = null;
            });
          },
        );
      }
      return;
    }

    // Short tap within 10px deadzone -> switch smoothly to Page 1 Player
    WindChimeHaptics.tap();
    widget.onSelectPage(ShellPageIndex.player);
  }

  void _onMiniPointerCancel(PointerCancelEvent event) {
    _miniLongPressTimer?.cancel();
    if (_miniFullscreenScrub) {
      _dismissScrubOverlayWithFade();
      ref.read(shellNavigationProvider.notifier).setFullscreenScrubActive(false);
      ref.read(playbackPositionProvider.notifier).setScrubbing(false);
    }
    final shouldSpringBack = _miniDraggingSong && _miniSlideOffset != 0.0;
    setState(() {
      _miniPressed = false;
      _miniDraggingSong = false;
    });
    if (shouldSpringBack) {
      _animateSlideOffset(
        to: 0.0,
        duration: WindChimeMotion.standard,
        curve: WindChimeMotion.jelly,
        onComplete: () {
          if (!mounted) return;
          setState(() {
            _miniSlideOffset = 0.0;
            _frozenPrevTrack = null;
            _frozenNextTrack = null;
          });
        },
      );
    }
  }

  /// Glides the previewed neighbor track straight into resting position (`x = 0`)
  /// while firing the Rust track switch immediately for 0ms audio latency & zero flicker!
  void _commitCarouselSwitch({
    required bool goNext,
    required MiniTrackPreviewDto targetPreview,
  }) {
    WindChimeHaptics.impact();
    _miniCommitting = true;
    final sourceId = _frozenCurrentTrackId;
    final targetOffset = goNext ? -_miniSlotWidth : _miniSlotWidth;

    // Trigger Rust track switch right away so audio responds with zero artificial delay
    ref
        .read(playbackProvider.notifier)
        .hintTrackSwitchDirection(goNext ? 1 : -1);
    if (goNext) {
      unawaited(rust_pb.nextTrack());
    } else {
      unawaited(rust_pb.prevTrack());
    }

    _animateSlideOffset(
      to: targetOffset,
      duration: const Duration(milliseconds: 210),
      curve: Curves.easeOutCubic,
      onComplete: () {
        if (!mounted) return;
        final liveTrackId = ref.read(playbackProvider).track?.id;
        final alreadyUpdated =
            liveTrackId != null && liveTrackId != sourceId;
        _optimisticClearTimer?.cancel();
        setState(() {
          _miniCommitting = false;
          _miniSlideOffset = 0.0;
          _frozenCurrentTitle = null;
          _frozenCurrentCover = null;
          _frozenPrevTrack = null;
          _frozenNextTrack = null;
          if (!alreadyUpdated) {
            _optimisticTrack = targetPreview;
            _optimisticSourceTrackId = sourceId;
          } else {
            _optimisticTrack = null;
            _optimisticSourceTrackId = null;
          }
        });
        if (!alreadyUpdated) {
          _optimisticClearTimer = Timer(const Duration(milliseconds: 650), () {
            if (!mounted) return;
            setState(() {
              _optimisticTrack = null;
              _optimisticSourceTrackId = null;
            });
          });
        }
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    // Strictly select discrete fields only — ZERO 5Hz rebuilds from playbackPositionProvider!
    final activePage = ref.watch(
      shellNavigationProvider.select((s) => s.activePage),
    );
    final mode = ref.watch(
      shellNavigationProvider.select((s) => s.taskbarMode),
    );
    final l10n = ref.watch(windChimeL10nProvider);
    final navLabels = [
      l10n.navQueue,
      l10n.navPlayer,
      l10n.navLibrary,
      l10n.navSettings,
    ];
    final isPlaying = ref.watch(playbackProvider.select((s) => s.isPlaying));
    final miniTitle = ref.watch(
      playbackProvider.select((s) => s.miniBarTitleFor(l10n)),
    );
    final thumbCoverPath = ref.watch(
      playbackProvider.select((s) => s.activeThumbCoverPath),
    );
    final trackId = ref.watch(playbackProvider.select((s) => s.track?.id));
    final livePrevTrack = ref.watch(
      playbackProvider.select((s) => s.prevTrack),
    );
    final liveNextTrack = ref.watch(
      playbackProvider.select((s) => s.nextTrack),
    );

    // Clear optimistic handoff as soon as Rust streams the switched track
    if (_optimisticTrack != null &&
        trackId != null &&
        trackId != _optimisticSourceTrackId) {
      _optimisticClearTimer?.cancel();
      _optimisticTrack = null;
      _optimisticSourceTrackId = null;
    }

    final glass = WindChimeGlassTheme.of(context);
    final bottomInset = MediaQuery.paddingOf(context).bottom;
    final screenWidth = MediaQuery.sizeOf(context).width;
    final barWidth = (screenWidth * 0.90).clamp(280.0, 520.0);

    final isHidden = mode == TaskbarMode.hidden;
    final isDouble = mode == TaskbarMode.doubleLayer;
    _syncLensHiddenDelay(isHidden);

    final double containerHeight = isDouble ? 105.0 : 50.0;
    final double hiddenShiftY = isHidden
        ? (containerHeight + 20.0 + bottomInset)
        : 0.0;
    final double lensHiddenShiftY = _lensHiddenDelayed
        ? (70.0 + bottomInset)
        : 0.0;

    return Stack(
      children: [
        // True Progressive Gaussian Blur (`0 <-> 10px`, `300ms ease`) Fullscreen Scrub Overlay
        if (_scrubOverlayMounted)
          Positioned.fill(
            child: IgnorePointer(
              ignoring: true,
              child: TweenAnimationBuilder<double>(
                tween: Tween<double>(
                  begin: 0.0,
                  end: _miniFullscreenScrub ? 1.0 : 0.0,
                ),
                duration: WindChimeMotion.standard,
                curve: Curves.ease,
                builder: (context, t, _) {
                  final clamped = t.clamp(0.0, 1.0);
                  final sigma = clamped * 10.0;
                  final Widget content = Container(
                    color: Colors.black.withValues(alpha: 0.02 * clamped),
                    alignment: const Alignment(0, 0.34), // ~67% viewport height
                    padding: const EdgeInsets.symmetric(horizontal: 28),
                    child: Opacity(
                      opacity: clamped,
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            '${formatDurationMs(_scrubPreviewMs)} / ${formatDurationMs(_scrubDurationMs)}',
                            style: TextStyle(
                              fontSize: 24,
                              fontWeight: FontWeight.w700,
                              color: glass.foregroundStrongColor,
                              fontFeatures: const [
                                FontFeature.tabularFigures(),
                              ],
                            ),
                          ),
                          const SizedBox(height: 16),
                          SizedBox(
                            width: barWidth,
                            child: WindChimeCapsuleProgressBar(
                              positionMs: _scrubPreviewMs,
                              durationMs: _scrubDurationMs,
                              height: 10,
                              showTimeLabels: false,
                              interactive: false,
                            ),
                          ),
                        ],
                      ),
                    ),
                  );
                  if (sigma <= 0.05) {
                    return content;
                  }
                  return BackdropFilter(
                    filter: ImageFilter.blur(sigmaX: sigma, sigmaY: sigma),
                    child: content,
                  );
                },
              ),
            ),
          ),

        // Main floating Taskbar anchored 20px above bottom safe inset
        Positioned(
          left: 0,
          right: 0,
          bottom: 20.0 + bottomInset,
          child: Center(
            child: LayoutBuilder(
              builder: (context, boxConstraints) {
                final actualWidth = barWidth.clamp(
                  0.0,
                  boxConstraints.maxWidth.isFinite
                      ? boxConstraints.maxWidth
                      : barWidth,
                );
                final lensWidth = (screenWidth * 0.25).clamp(72.0, 130.0);
                final iconCenterX = _spaceEvenlyIconCenterX(
                  activePage,
                  actualWidth,
                );
                final actualLensLeft = (iconCenterX - lensWidth / 2.0).clamp(
                  -6.0,
                  actualWidth - lensWidth + 6.0,
                );

                return SizedBox(
                  width: actualWidth,
                  height: 105.0,
                  child: Stack(
                    clipBehavior: Clip.none,
                    alignment: Alignment.bottomCenter,
                    children: [
                      // Glass shell smoothly morphing between 50px (single) and 105px (double)
                      AnimatedPositioned(
                        duration: WindChimeMotion.standard,
                        curve: WindChimeMotion.jelly,
                        left: 0,
                        right: 0,
                        bottom: -hiddenShiftY,
                        height: containerHeight,
                        child: AnimatedScale(
                          scale: (_navPressed || _miniPressed)
                              ? WindChimeMotion.scaleContainerPress
                              : 1.0,
                          duration: WindChimeMotion.fast,
                          curve: WindChimeMotion.snappyPress,
                          child: ClipRRect(
                            borderRadius: BorderRadius.circular(25),
                            child: Stack(
                              children: [
                                Positioned.fill(
                                  child: WindChimeGlassContainer(
                                    forceBackdropBlur: true,
                                    backdropSigma: 10,
                                    borderRadius: BorderRadius.circular(25),
                                    child: Stack(
                                      children: [
                                        // Upper 50px Mini Player bar (`musicbar.css:17-23`)
                                        AnimatedPositioned(
                                          duration: WindChimeMotion.standard,
                                          curve: isDouble
                                              ? Curves.ease
                                              : WindChimeMotion.jelly,
                                          top: isDouble ? 0 : -55,
                                          left: 0,
                                          right: 0,
                                          height: 50,
                                          child: _buildMiniPlayerRow(
                                            glass: glass,
                                            isPlaying: isPlaying,
                                            miniVisible: isDouble && !isHidden,
                                            title: miniTitle,
                                            thumbCoverPath: thumbCoverPath,
                                            trackId: trackId,
                                            prevTrack: livePrevTrack,
                                            nextTrack: liveNextTrack,
                                            l10n: l10n,
                                          ),
                                        ),

                                        // Lower 50px 4-Icon Nav Row (`taskbar.css:44` subtleOvershoot!)
                                        AnimatedPositioned(
                                          duration: WindChimeMotion.standard,
                                          curve:
                                              WindChimeMotion.subtleOvershoot,
                                          top: isDouble ? 55 : 0,
                                          left: 0,
                                          right: 0,
                                          height: 50,
                                          child: _buildNavIconRow(
                                            activePage,
                                            glass,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ),

                                // Crisp 3px Double-Capsule Top Progress Bar rendered ABOVE glass specular rim
                                if (isDouble)
                                  AnimatedPositioned(
                                    duration: const Duration(milliseconds: 100),
                                    curve: Curves.ease,
                                    top: _miniFullscreenScrub ? -3.0 : 0.0,
                                    left: 0,
                                    right: 0,
                                    height: 3.0,
                                    child: const IgnorePointer(
                                      child: _MiniBarTopProgressLine(),
                                    ),
                                  ),
                              ],
                            ),
                          ),
                        ),
                      ),

                      // Material B Crystal Water-Drop Lens (ZERO blur, ZERO milky fill, 50ms delayed hide/show!)
                      AnimatedPositioned(
                        duration: WindChimeMotion.standard,
                        curve: WindChimeMotion.jelly,
                        left: actualLensLeft,
                        bottom: -lensHiddenShiftY,
                        width: lensWidth,
                        height: 50,
                        child: IgnorePointer(
                          child: AnimatedScale(
                            scale: _lensFocused
                                ? WindChimeMotion.scaleLensFocus
                                : (_navPressed
                                      ? WindChimeMotion.scaleContainerPress
                                      : 1.0),
                            duration: WindChimeMotion.standard,
                            curve: WindChimeMotion.jelly,
                            child: RepaintBoundary(
                              child: WindChimeGlassContainer(
                                material: WindChimeGlassMaterial.lens,
                                borderRadius: BorderRadius.circular(25),
                                child: const SizedBox.expand(),
                              ),
                            ),
                          ),
                        ),
                      ),

                      // Top-most transparent 50px Navigation Gesture Hit Zone (above lens!)
                      if (!isHidden)
                        Positioned(
                          left: 0,
                          right: 0,
                          bottom: 0,
                          height: 50,
                          child: Listener(
                            behavior: HitTestBehavior.opaque,
                            onPointerDown: (e) => _handleNavPointerDown(
                              e.localPosition,
                              actualWidth,
                            ),
                            onPointerMove: (e) => _handleNavPointerMove(
                              e.localPosition,
                              actualWidth,
                            ),
                            onPointerUp: (_) => _handleNavPointerUp(),
                            onPointerCancel: (_) => _handleNavPointerUp(),
                            child: Row(
                              children: List.generate(4, (index) {
                                return Expanded(
                                  child: Semantics(
                                    button: true,
                                    label: navLabels[index],
                                    selected: index == activePage,
                                    child: const ColoredBox(
                                      color: Colors.transparent,
                                      child: SizedBox.expand(),
                                    ),
                                  ),
                                );
                              }),
                            ),
                          ),
                        ),
                    ],
                  ),
                );
              },
            ),
          ),
        ),
      ],
    );
  }

  /// Exact `taskbar.css:54-65`: `justify-content: space-evenly`, `25×25px` SVG icons.
  Widget _buildNavIconRow(int activePage, WindChimeGlassTheme glass) {
    return ExcludeSemantics(
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceEvenly,
        children: List.generate(4, (index) {
          final selected = index == activePage;
          final targetColor = selected
              ? glass.accentColor
              : glass.foregroundColor;
          return SizedBox(
            width: _navIconSize,
            height: _navIconSize,
            child: TweenAnimationBuilder<Color?>(
              tween: ColorTween(end: targetColor),
              duration: WindChimeMotion.standard,
              curve: Curves.ease,
              builder: (_, color, _) => WindChimeIcon(
                _navIcons[index],
                size: _navIconSize,
                color: color ?? targetColor,
              ),
            ),
          );
        }),
      ),
    );
  }

  Widget _buildMiniPlayerRow({
    required WindChimeGlassTheme glass,
    required bool isPlaying,
    required bool miniVisible,
    required String title,
    required String? thumbCoverPath,
    required Object? trackId,
    required MiniTrackPreviewDto? prevTrack,
    required MiniTrackPreviewDto? nextTrack,
    required WindChimeL10n l10n,
  }) {
    // Freeze active title & neighbors during live drag / commit / rebound so catching
    // mid-rebound NEVER drops neighbor previews or slides the current title unexpectedly!
    final bool useFrozen =
        _miniDraggingSong || _miniCommitting || _miniSlideOffset.abs() > 0.5;
    final String centerTitle = useFrozen
        ? (_frozenCurrentTitle ?? title)
        : (_optimisticTrack != null
              ? _miniLabelForPreview(_optimisticTrack!, l10n)
              : title);
    final String? displayCover = _miniDraggingSong
        ? _frozenCurrentCover
        : (_optimisticTrack != null
              ? _optimisticTrack!.thumbCoverPath
              : thumbCoverPath);
    final Object? displayTrackId = _miniDraggingSong
        ? _frozenCurrentTrackId
        : (_optimisticTrack != null ? _optimisticTrack!.trackId : trackId);
    final MiniTrackPreviewDto? activePrev = useFrozen
        ? (_frozenPrevTrack ?? prevTrack)
        : prevTrack;
    final MiniTrackPreviewDto? activeNext = useFrozen
        ? (_frozenNextTrack ?? nextTrack)
        : nextTrack;

    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(25),
        boxShadow: const [
          BoxShadow(
            color: Color.fromRGBO(0, 0, 0, 0.08),
            offset: Offset(1, 1),
            blurRadius: 10,
            blurStyle: BlurStyle.outer,
          ),
        ],
      ),
      child: Row(
        children: [
          // Left compound-gesture zone: pinned stationary vinyl cover + stacked title-only swipe!
          Expanded(
            child: Listener(
              behavior: HitTestBehavior.opaque,
              onPointerDown: _onMiniPointerDown,
              onPointerMove: _onMiniPointerMove,
              onPointerUp: _onMiniPointerUp,
              onPointerCancel: _onMiniPointerCancel,
              child: Padding(
                padding: const EdgeInsets.only(left: 12.5, right: 6),
                child: Row(
                  children: [
                    // Stationary 25×25 Vinyl Cover — NEVER slides horizontally!
                    WindChimeVinylDisc(
                      coverPath: displayCover,
                      size: 25,
                      isPlaying: isPlaying,
                      trackKey: displayTrackId,
                      active: miniVisible,
                      restingRadiusFraction: 0.25,
                      showShadow: false,
                    ),
                    const SizedBox(width: 12.5),

                    // Stacked ("堆叠式") Title-Only Swipe Area:
                    // - Swipe Left (dx < 0 -> Next): Current title stays STATIONARY underneath;
                    //   Next title slides in from the right edge covering it.
                    // - Swipe Right (dx > 0 -> Prev): Previous title stays STATIONARY underneath;
                    //   Current title slides rightward off the stack uncovering Previous title!
                    Expanded(
                      child: LayoutBuilder(
                        builder: (context, constraints) {
                          final slotW =
                              constraints.maxWidth.isFinite &&
                                  constraints.maxWidth > 0
                              ? constraints.maxWidth
                              : 220.0;
                          _miniSlotWidth = slotW;
                          final dx = _miniSlideOffset;
                          final absDx = dx.abs();
                          final double depth = (absDx / (slotW * 0.85)).clamp(
                            0.0,
                            1.0,
                          );
                          final double incomingOpacity =
                              (0.60 +
                                      0.40 *
                                          (absDx / _switchThresholdPx).clamp(
                                            0.0,
                                            1.0,
                                          ));

                          // Idle state: render single stationary title cleanly
                          if (absDx <= 0.5) {
                            return Align(
                              alignment: Alignment.centerLeft,
                              child: _buildMiniTitleText(
                                text: centerTitle,
                                color: glass.foregroundStrongColor,
                              ),
                            );
                          }

                          // Swipe LEFT (`dx < 0` -> Next): Current stays stationary on bottom
                          // and smoothly scales BACKWARD into depth (1.0 -> 0.84) & fades (1.0 -> 0.18)
                          // as Next slides in from the right through a soft edge-fade portal.
                          if (dx < 0 && activeNext != null) {
                            final splitX = (slotW + dx).clamp(0.0, slotW);
                            final bottomScale = lerpDouble(1.0, 0.84, depth)!;
                            final bottomOpacity = lerpDouble(1.0, 0.18, depth)!;
                            final double rightFadeStop =
                                ((slotW - 22.0) / slotW).clamp(0.65, 0.96);
                            return ShaderMask(
                              blendMode: BlendMode.dstIn,
                              shaderCallback: (bounds) => LinearGradient(
                                begin: Alignment.centerLeft,
                                end: Alignment.centerRight,
                                colors: const [
                                  Colors.white,
                                  Colors.white,
                                  Colors.transparent,
                                ],
                                stops: [0.0, rightFadeStop, 1.0],
                              ).createShader(bounds),
                              child: ClipRect(
                                child: Stack(
                                  clipBehavior: Clip.none,
                                  children: [
                                    if (splitX > 0.5)
                                      _buildStationaryClippedTitle(
                                        clipWidth: splitX,
                                        fullWidth: slotW,
                                        text: centerTitle,
                                        color: glass.foregroundStrongColor,
                                        opacity: bottomOpacity,
                                        scale: bottomScale,
                                      ),
                                    Positioned(
                                      left: splitX,
                                      top: 0,
                                      bottom: 0,
                                      width: slotW,
                                      child: Opacity(
                                        opacity: incomingOpacity,
                                        child: Align(
                                          alignment: Alignment.centerLeft,
                                          child: _buildMiniTitleText(
                                            text: _miniLabelForPreview(
                                              activeNext,
                                              l10n,
                                            ),
                                            color: glass.foregroundStrongColor,
                                          ),
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            );
                          }

                          // Swipe RIGHT (`dx > 0` -> Prev): Previous stays stationary on bottom
                          // and smoothly scales FORWARD out of depth (0.84 -> 1.0) & fades in (0.18 -> 1.0)
                          // as Current slides rightward out through a soft gradient fade!
                          if (dx > 0 && activePrev != null) {
                            final splitX = dx.clamp(0.0, slotW);
                            final bottomScale = lerpDouble(0.84, 1.0, depth)!;
                            final bottomOpacity = lerpDouble(0.18, 1.0, depth)!;
                            final double leftFadeStop =
                                (12.0 / slotW).clamp(0.02, 0.14);
                            final double rightFadeStop =
                                ((slotW - 22.0) / slotW).clamp(0.65, 0.96);
                            return ShaderMask(
                              blendMode: BlendMode.dstIn,
                              shaderCallback: (bounds) => LinearGradient(
                                begin: Alignment.centerLeft,
                                end: Alignment.centerRight,
                                colors: const [
                                  Colors.transparent,
                                  Colors.white,
                                  Colors.white,
                                  Colors.transparent,
                                ],
                                stops: [0.0, leftFadeStop, rightFadeStop, 1.0],
                              ).createShader(bounds),
                              child: ClipRect(
                                child: Stack(
                                  clipBehavior: Clip.none,
                                  children: [
                                    if (splitX > 0.5)
                                      _buildStationaryClippedTitle(
                                        clipWidth: splitX,
                                        fullWidth: slotW,
                                        text: _miniLabelForPreview(
                                          activePrev,
                                          l10n,
                                        ),
                                        color: glass.foregroundStrongColor,
                                        opacity: bottomOpacity,
                                        scale: bottomScale,
                                      ),
                                    Positioned(
                                      left: splitX,
                                      top: 0,
                                      bottom: 0,
                                      width: slotW,
                                      child: Opacity(
                                        opacity: (1.0 - depth * 0.25).clamp(
                                          0.75,
                                          1.0,
                                        ),
                                        child: Align(
                                          alignment: Alignment.centerLeft,
                                          child: _buildMiniTitleText(
                                            text: centerTitle,
                                            color: glass.foregroundStrongColor,
                                          ),
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            );
                          }

                          // Dead-end rubber-band fallback when no neighbor exists in drag direction
                          return ClipRect(
                            child: Transform.translate(
                              offset: Offset(dx, 0),
                              child: Align(
                                alignment: Alignment.centerLeft,
                                child: _buildMiniTitleText(
                                  text: centerTitle,
                                  color: glass.foregroundStrongColor,
                                ),
                              ),
                            ),
                          );
                        },
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),

          // Right isolated 50px Play / Pause button with slide-out-right morph
          SizedBox(
            width: 50,
            height: 50,
            child: WindChimeTactileButton(
              onTap: () {
                if (trackId == null) return;
                WindChimeHaptics.impact();
                unawaited(rust_pb.togglePlayPause());
              },
              pressedScale: WindChimeMotion.scaleIconPress,
              semanticLabel: isPlaying ? l10n.pause : l10n.play,
              builder: (_, fg, _) => WindChimeMiniPlayPauseIcon(
                isPlaying: isPlaying,
                color: fg,
                size: 25,
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// Renders the stationary underlying title strictly inside `[0 .. clipWidth]` with a
  /// delicate trailing-edge feather (`<= 14px`) right under the sliding top title seam
  /// so stacked letters never visually collide!
  Widget _buildStationaryClippedTitle({
    required double clipWidth,
    required double fullWidth,
    required String text,
    required Color color,
    required double opacity,
    required double scale,
  }) {
    final double fadePx = math.min(
      14.0,
      math.min(clipWidth, math.max(0.0, fullWidth - clipWidth)),
    );
    final bool applyFeather = fadePx > 0.5 && clipWidth > 0.5;
    final double stop = applyFeather
        ? ((clipWidth - fadePx) / clipWidth).clamp(0.0, 1.0)
        : 1.0;

    return Positioned(
      left: 0,
      top: 0,
      bottom: 0,
      width: clipWidth,
      child: ShaderMask(
        blendMode: BlendMode.dstIn,
        shaderCallback: (bounds) => LinearGradient(
          begin: Alignment.centerLeft,
          end: Alignment.centerRight,
          colors: [
            Colors.white,
            Colors.white,
            applyFeather ? Colors.transparent : Colors.white,
          ],
          stops: [0.0, stop, 1.0],
        ).createShader(bounds),
        child: ClipRect(
          child: Opacity(
            opacity: opacity,
            child: OverflowBox(
              alignment: Alignment.centerLeft,
              minWidth: fullWidth,
              maxWidth: fullWidth,
              child: Transform.scale(
                scale: scale,
                alignment: Alignment.centerLeft,
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: _buildMiniTitleText(text: text, color: color),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildMiniTitleText({required String text, required Color color}) {
    return Text(
      text,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(
        fontSize: 13,
        fontWeight: FontWeight.w600,
        color: color,
      ),
    );
  }
}

/// Isolated 5Hz consumer painting the exact `musicbar.css:102-117` 2.5px double-capsule
/// progress bar with `100ms ease` smooth retract when resetting to `0`.
class _MiniBarTopProgressLine extends ConsumerStatefulWidget {
  const _MiniBarTopProgressLine();

  @override
  ConsumerState<_MiniBarTopProgressLine> createState() =>
      _MiniBarTopProgressLineState();
}

class _MiniBarTopProgressLineState
    extends ConsumerState<_MiniBarTopProgressLine> {
  double _prevRatio = 0.0;
  bool _animateReset = false;
  Timer? _resetTimer;

  @override
  void dispose() {
    _resetTimer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final ratio = ref.watch(playbackPositionProvider.select((s) => s.ratio));
    final accent = WindChimeGlassTheme.of(context).accentColor;

    if (ratio == 0.0 && _prevRatio > 0.0 && !_animateReset) {
      _resetTimer?.cancel();
      _animateReset = true;
      _resetTimer = Timer(const Duration(milliseconds: 100), () {
        if (mounted) setState(() => _animateReset = false);
      });
    }
    _prevRatio = ratio;

    return LayoutBuilder(
      builder: (context, constraints) {
        final w = constraints.maxWidth;
        final clamped = ratio.clamp(0.0, 1.0);
        final fillW = clamped > 0.0 ? (w * clamped).clamp(4.0, w) : 0.0;
        return Align(
          alignment: Alignment.centerLeft,
          child: AnimatedContainer(
            duration: _animateReset
                ? const Duration(milliseconds: 100)
                : Duration.zero,
            curve: Curves.ease,
            width: fillW,
            height: 3.0,
            decoration: BoxDecoration(
              color: accent,
              borderRadius: BorderRadius.circular(1.5),
            ),
          ),
        );
      },
    );
  }
}
