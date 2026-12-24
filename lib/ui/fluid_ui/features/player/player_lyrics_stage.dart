import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' show lerpDouble;

import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:windchime/core/platform/windchime_haptics.dart';
import 'package:windchime/core/state/windchime_state.dart';
import 'package:windchime/ui/fluid_ui/theme/windchime_glass_theme.dart';
import 'package:windchime/core/l10n/windchime_l10n.dart';
import 'package:windchime/ui/fluid_ui/theme/windchime_motion.dart';
import 'package:windchime/ui/fluid_ui/widgets/feather_mask.dart';
import 'package:windchime/ui/fluid_ui/widgets/glass_container.dart';
import 'package:windchime/ui/fluid_ui/widgets/tactile_glass_button.dart';
import 'package:windchime/ui/fluid_ui/features/player/vinyl_cover_disc.dart';
import 'package:windchime/src/rust/api/dto.dart';

/// Silky fluid deceleration curve (zero sticky pause, zero rubbery overshoot).
const Curve _kFluidDecelCurve = Cubic(0.22, 1.0, 0.36, 1.0);

/// Pure O(log N) lookup for the active synced lyric row at [positionMs].
///
/// Returns `-1` when [lines] is empty, unsynced, or before the very first timestamp.
int findActiveLyricIndex(List<LyricLineDto> lines, int positionMs) {
  if (lines.isEmpty || lines.first.timeMs == null) return -1;
  int lo = 0;
  int hi = lines.length - 1;
  int ans = -1;
  while (lo <= hi) {
    final mid = (lo + hi) >> 1;
    final ts = lines[mid].timeMs?.toInt();
    if (ts == null) {
      hi = mid - 1;
      continue;
    }
    if (ts <= positionMs) {
      ans = mid;
      lo = mid + 1;
    } else {
      hi = mid - 1;
    }
  }
  return ans;
}

/// Computes horizontal directional staggered offset & opacity for Cover <-> Lyrics switching.
///
/// - `direction == +1` (user swiped LEFT): outgoing glides smoothly LEFT (`-dx`, continuing
///   from exact 1:1 release offset [startDragDx] with zero rebound), incoming cascades in
///   tier-by-tier from RIGHT (`+dx -> 0`).
/// - `direction == -1` (user swiped RIGHT): outgoing glides smoothly RIGHT (`+dx`), incoming
///   cascades in tier-by-tier from LEFT (`-dx -> 0`).
({double dx, double opacity}) computeDirectionalStaggerTransform({
  required double progress,
  required int tierIndex,
  required int direction,
  required bool isEntering,
  double baseTravelPx = 76.0,
  double startDragDx = 0.0,
}) {
  final dir = direction < 0 ? -1.0 : 1.0;
  final rank = tierIndex.clamp(0, 7);
  final p = progress.clamp(0.0, 1.0);

  if (isEntering) {
    final start = (0.04 + rank * 0.040).clamp(0.0, 0.36);
    final end = (start + 0.56).clamp(0.56, 1.0);
    final localT = ((p - start) / (end - start)).clamp(0.0, 1.0);
    final easedPos = _kFluidDecelCurve.transform(localT);
    final fadeEnd = (start + 0.28).clamp(start + 0.06, 1.0);
    final fadeT = ((p - start) / (fadeEnd - start)).clamp(0.0, 1.0);
    final opacity = Curves.easeOut.transform(fadeT).clamp(0.0, 1.0);
    final travel = baseTravelPx + rank * 14.0;
    return (dx: dir * travel * (1.0 - easedPos), opacity: opacity);
  } else {
    final start = (rank * 0.016).clamp(0.0, 0.12);
    final end = (start + 0.34).clamp(0.32, 0.50);
    final localT = ((p - start) / (end - start)).clamp(0.0, 1.0);
    // EaseOutCubic continues finger velocity immediately with zero sticky lag!
    final eased = Curves.easeOutCubic.transform(localT);
    final targetDx =
        -dir * (baseTravelPx + 80.0 + rank * 10.0 + startDragDx.abs() * 0.45);
    return (
      dx: startDragDx + (targetDx - startDragDx) * eased,
      opacity: (1.0 - eased).clamp(0.0, 1.0),
    );
  }
}

/// Computes lockstep full-viewport vertical reel transform for track switching:
///
/// - `trackDirection == +1` (Next track / 下一首):
///   - Outgoing old lyrics slide **UP** out (`0 -> -travelPx`);
///   - Incoming new lyrics slide **UP from bottom** in (`+travelPx -> 0`).
/// - `trackDirection == -1` (Previous track / 上一首):
///   - Outgoing old lyrics slide **DOWN** out (`0 -> +travelPx`);
///   - Incoming new lyrics slide **DOWN from top** in (`-travelPx -> 0`).
///
/// Both layers share the exact same fluid curve so `|inDy - outDy| == travelPx` at every
/// frame — old and new lyrics NEVER overlap by even 1 pixel!
({double dy, double opacity}) computeTrackRollTransform({
  required double progress,
  required int trackDirection,
  required bool isEntering,
  double travelPx = 360.0,
}) {
  final dir = trackDirection < 0 ? -1.0 : 1.0;
  final p = progress.clamp(0.0, 1.0);
  final eased = _kFluidDecelCurve.transform(p);

  if (!isEntering) {
    // Next (+1): old slides UP (0 -> -travelPx); Prev (-1): old slides DOWN (0 -> +travelPx)
    final fadeT = (p / 0.72).clamp(0.0, 1.0);
    return (
      dy: -dir * travelPx * eased,
      opacity: (1.0 - Curves.easeOut.transform(fadeT)).clamp(0.0, 1.0),
    );
  } else {
    // Next (+1): new slides UP from bottom (+travelPx -> 0);
    // Prev (-1): new slides DOWN from top (-travelPx -> 0).
    final fadeT = ((p - 0.08) / 0.50).clamp(0.0, 1.0);
    return (
      dy: dir * travelPx * (1.0 - eased),
      opacity: Curves.easeOut.transform(fadeT).clamp(0.0, 1.0),
    );
  }
}

/// Upper 50% Player Stage switching between the rotating Vinyl Album Cover and the
/// Liquid Glass Synchronized Lyrics view via smooth 1:1 left/right swipes.
class WindChimePlayerCoverLyricsStage extends ConsumerStatefulWidget {
  const WindChimePlayerCoverLyricsStage({
    super.key,
    required this.width,
    required this.height,
    required this.contentWidth,
    required this.coverSize,
    required this.coverPath,
    required this.isPlaying,
    required this.trackId,
    required this.trackSwitchDirection,
    required this.showLyrics,
    required this.transitionDirection,
    required this.onRequestToggleLyrics,
    this.tapCoverToggleLyrics = false,
    this.coverSwipeAction = CoverSwipeAction.lyrics,
    this.onRequestSwitchTrack,
  });

  final double width;
  final double height;
  final double contentWidth;
  final double coverSize;
  final String? coverPath;
  final bool isPlaying;
  final int? trackId;
  final int trackSwitchDirection;
  final bool showLyrics;
  final int transitionDirection;
  final void Function(bool nextShowLyrics, int direction) onRequestToggleLyrics;
  final bool tapCoverToggleLyrics;
  final CoverSwipeAction coverSwipeAction;
  final void Function(int direction)? onRequestSwitchTrack;

  @override
  ConsumerState<WindChimePlayerCoverLyricsStage> createState() =>
      _WindChimePlayerCoverLyricsStageState();
}

class _WindChimePlayerCoverLyricsStageState
    extends ConsumerState<WindChimePlayerCoverLyricsStage>
    with TickerProviderStateMixin {
  static const double _swipeDistanceThreshold = 42.0;
  static const double _swipeVelocityThreshold = 220.0;

  late final AnimationController _transitionCtrl;
  late final AnimationController _dragResetCtrl;

  late bool _currentShowLyrics;
  bool _fromShowLyrics = false;
  bool _transitioning = false;
  bool _verticalTapTransition = false;
  int _direction = 1; // +1: swiped left (enter from right), -1: swiped right (enter from left)

  double _dragRawDx = 0.0;
  double _dragVisualDx = 0.0;
  double _dragResetStartDx = 0.0;
  double _exitStartDragDx = 0.0;
  bool _isDragging = false;

  @override
  void initState() {
    super.initState();
    _currentShowLyrics = widget.showLyrics;
    _fromShowLyrics = widget.showLyrics;
    _direction = widget.transitionDirection < 0 ? -1 : 1;

    _transitionCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 400),
    )..addStatusListener((status) {
        if (status == AnimationStatus.completed && mounted) {
          setState(() {
            _transitioning = false;
            _fromShowLyrics = _currentShowLyrics;
            _exitStartDragDx = 0.0;
          });
        }
      });
    _transitionCtrl.value = 1.0;

    _dragResetCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 200),
    )..addListener(() {
        if (!mounted || _isDragging || _transitioning) return;
        final t = Curves.easeOutCubic.transform(_dragResetCtrl.value);
        setState(() {
          _dragVisualDx = _dragResetStartDx * (1.0 - t);
        });
      });
  }

  @override
  void didUpdateWidget(covariant WindChimePlayerCoverLyricsStage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.showLyrics != widget.showLyrics) {
      _dragResetCtrl.stop();
      setState(() {
        _fromShowLyrics = _currentShowLyrics;
        _currentShowLyrics = widget.showLyrics;
        _direction = widget.transitionDirection < 0 ? -1 : 1;
        _transitioning = true;
        // Latch exact 1:1 release drag offset so outgoing glides away with zero rebound!
        _exitStartDragDx = _dragVisualDx;
        _dragRawDx = 0.0;
        _dragVisualDx = 0.0;
        _isDragging = false;
      });
      _transitionCtrl.forward(from: 0.0);
    }
  }

  @override
  void dispose() {
    _transitionCtrl.dispose();
    _dragResetCtrl.dispose();
    super.dispose();
  }

  void _glideDragBackToZero() {
    if (_dragVisualDx.abs() < 0.5) {
      setState(() => _dragVisualDx = 0.0);
      return;
    }
    _dragResetStartDx = _dragVisualDx;
    _dragResetCtrl.forward(from: 0.0);
  }

  void _onHorizontalDragStart(DragStartDetails details) {
    if (_transitioning) return;
    _dragResetCtrl.stop();
    setState(() {
      _isDragging = true;
      _dragRawDx = 0.0;
      _dragVisualDx = 0.0;
    });
  }

  void _onHorizontalDragUpdate(DragUpdateDetails details) {
    if (!_isDragging || _transitioning) return;
    _dragRawDx += details.delta.dx;
    setState(() {
      // Smooth 1:1 finger tracking (ZERO sticky/viscous damping!)
      _dragVisualDx = _dragRawDx.clamp(-widget.width, widget.width);
    });
  }

  void _onHorizontalDragEnd(DragEndDetails details) {
    if (!_isDragging) return;
    final velocity = details.primaryVelocity ?? 0.0;
    final rawDx = _dragRawDx;
    _isDragging = false;
    _dragRawDx = 0.0;

    final triggered =
        rawDx.abs() >= _swipeDistanceThreshold ||
        velocity.abs() >= _swipeVelocityThreshold;
    if (!triggered) {
      _glideDragBackToZero();
      return;
    }

    final swipedLeft = rawDx.abs() >= 10.0 ? rawDx < 0 : velocity < 0;
    final int dir = swipedLeft ? 1 : -1;

    // W38: Cover horizontal swipe can switch Next/Previous track when configured.
    if (!_currentShowLyrics &&
        widget.coverSwipeAction == CoverSwipeAction.track) {
      WindChimeHaptics.tap();
      widget.onRequestSwitchTrack?.call(dir);
      _glideDragBackToZero();
      return;
    }

    // Horizontal swipe always uses staggered directional cascade.
    _verticalTapTransition = false;
    WindChimeHaptics.tap();
    widget.onRequestToggleLyrics(!_currentShowLyrics, dir);
  }

  void _triggerVerticalTapToggle(bool nextShowLyrics) {
    if (_transitioning || _currentShowLyrics == nextShowLyrics) return;
    _verticalTapTransition = true;
    WindChimeHaptics.tap();
    widget.onRequestToggleLyrics(nextShowLyrics, nextShowLyrics ? 1 : -1);
  }

  void _onHorizontalDragCancel() {
    if (!_isDragging) return;
    _isDragging = false;
    _dragRawDx = 0.0;
    _glideDragBackToZero();
  }

  @override
  Widget build(BuildContext context) {
    final lyricsState = ref.watch(trackLyricsProvider);
    final prefs = ref.watch(
      uiPrefsProvider.select(
        (s) => (priority: s.lyricsPriority, fontSize: s.lyricsFontSize),
      ),
    );
    final glass = WindChimeGlassTheme.of(context);
    final l10n = ref.watch(windChimeL10nProvider);

    final bool showCoverLayer =
        !_currentShowLyrics || (_transitioning && !_fromShowLyrics);
    final bool showLyricsLayer =
        _currentShowLyrics || (_transitioning && _fromShowLyrics);

    return GestureDetector(
      key: const ValueKey<String>('player_cover_lyrics_gesture_zone'),
      behavior: HitTestBehavior.translucent,
      onHorizontalDragStart: _onHorizontalDragStart,
      onHorizontalDragUpdate: _onHorizontalDragUpdate,
      onHorizontalDragEnd: _onHorizontalDragEnd,
      onHorizontalDragCancel: _onHorizontalDragCancel,
      child: ClipRect(
        child: SizedBox(
          width: widget.width,
          height: widget.height,
          child: AnimatedBuilder(
            animation: _transitionCtrl,
            builder: (context, _) {
              final progress = _transitioning ? _transitionCtrl.value : 1.0;

              return Stack(
                fit: StackFit.expand,
                children: [
                  // Explicit stable ValueKeys on BOTH Stack layers prevent Flutter from
                  // re-matching Lyrics to Cover's Element slot when Cover unmounts at
                  // transition end (eliminates the Cover -> Lyrics completion flash!).
                  if (showCoverLayer)
                    _buildCoverLayer(
                      progress: progress,
                      isIncoming: !_currentShowLyrics,
                    ),
                  if (showLyricsLayer)
                    _buildLyricsLayer(
                      progress: progress,
                      isIncoming: _currentShowLyrics,
                      lyricsState: lyricsState,
                      priority: prefs.priority,
                      fontSize: prefs.fontSize,
                      glass: glass,
                      l10n: l10n,
                    ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }

  Widget _buildCoverLayer({
    required double progress,
    required bool isIncoming,
  }) {
    double dx = 0.0;
    double dy = 0.0;
    double scale = 1.0;
    double opacity = 1.0;

    if (_transitioning) {
      if (_verticalTapTransition) {
        if (isIncoming) {
          // Returning to Cover: glide smoothly DOWN from top into center
          final localT = ((progress - 0.06) / 0.94).clamp(0.0, 1.0);
          final eased = _kFluidDecelCurve.transform(localT);
          final fadeT = ((progress - 0.06) / 0.36).clamp(0.0, 1.0);
          dy = -widget.height * 0.55 * (1.0 - eased);
          scale = 0.93 + 0.07 * eased;
          opacity = Curves.easeOut.transform(fadeT).clamp(0.0, 1.0);
        } else {
          // Leaving Cover on tap: fly smoothly UP off the stage
          final localT = (progress / 0.52).clamp(0.0, 1.0);
          final eased = Curves.easeOutCubic.transform(localT);
          dy = -widget.height * 0.72 * eased;
          scale = 1.0 - 0.08 * eased;
          opacity = (1.0 - eased).clamp(0.0, 1.0);
        }
      } else {
        final dir = _direction < 0 ? -1.0 : 1.0;
        if (isIncoming) {
          final localT = ((progress - 0.10) / 0.90).clamp(0.0, 1.0);
          final easedPos = _kFluidDecelCurve.transform(localT);
          final fadeT = ((progress - 0.10) / 0.34).clamp(0.0, 1.0);
          dx = dir * widget.width * 0.50 * (1.0 - easedPos);
          scale = 0.94 + 0.06 * easedPos;
          opacity = Curves.easeOut.transform(fadeT).clamp(0.0, 1.0);
        } else {
          // Continue smoothly from exact 1:1 release drag offset with zero sticky pause!
          final localT = (progress / 0.38).clamp(0.0, 1.0);
          final eased = Curves.easeOutCubic.transform(localT);
          final targetDx =
              -dir * (widget.width * 0.62 + _exitStartDragDx.abs() * 0.35);
          final startOpacity =
              (1.0 - (_exitStartDragDx.abs() / widget.width) * 0.45).clamp(
                0.45,
                1.0,
              );
          dx = _exitStartDragDx + (targetDx - _exitStartDragDx) * eased;
          scale = 1.0 - 0.06 * eased;
          opacity = (startOpacity * (1.0 - eased)).clamp(0.0, 1.0);
        }
      }
    } else if (!_currentShowLyrics) {
      dx = _dragVisualDx;
      opacity = (1.0 - (_dragVisualDx.abs() / widget.width) * 0.45).clamp(
        0.45,
        1.0,
      );
    }

    return IgnorePointer(
      key: const ValueKey<String>('player_cover_layer'),
      ignoring: !isIncoming || _transitioning,
      child: Opacity(
        opacity: opacity.clamp(0.0, 1.0),
        child: Transform.translate(
          offset: Offset(dx, dy),
          child: Transform.scale(
            scale: scale,
            child: Center(
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: widget.tapCoverToggleLyrics
                    ? () => _triggerVerticalTapToggle(true)
                    : null,
                child: WindChimeVinylDisc(
                  coverPath: widget.coverPath,
                  size: widget.coverSize,
                  isPlaying: widget.isPlaying && !_currentShowLyrics,
                  trackKey: widget.trackId,
                  restingRadiusFraction: 0.05,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildLyricsLayer({
    required double progress,
    required bool isIncoming,
    required TrackLyricsViewState lyricsState,
    required LyricsSourcePriorityDto priority,
    required double fontSize,
    required WindChimeGlassTheme glass,
    required WindChimeL10n l10n,
  }) {
    final dragDx = (!_transitioning && _currentShowLyrics) ? _dragVisualDx : 0.0;
    final bool useVertical = _transitioning && _verticalTapTransition;
    double verticalDy = 0.0;
    double verticalOpacity = 1.0;
    if (useVertical) {
      if (isIncoming) {
        // Lyrics rise smoothly UP from bottom
        final localT = ((progress - 0.06) / 0.94).clamp(0.0, 1.0);
        final eased = _kFluidDecelCurve.transform(localT);
        final fadeT = ((progress - 0.06) / 0.34).clamp(0.0, 1.0);
        verticalDy = widget.height * 0.48 * (1.0 - eased);
        verticalOpacity = Curves.easeOut.transform(fadeT).clamp(0.0, 1.0);
      } else {
        // Lyrics glide smoothly DOWN out when returning to cover via side-edge tap
        final localT = (progress / 0.48).clamp(0.0, 1.0);
        final eased = Curves.easeOutCubic.transform(localT);
        verticalDy = widget.height * 0.48 * eased;
        verticalOpacity = (1.0 - eased).clamp(0.0, 1.0);
      }
    }
    final dragOpacity = (!_transitioning && _currentShowLyrics)
        ? (1.0 - (_dragVisualDx.abs() / widget.width) * 0.45).clamp(0.45, 1.0)
        : verticalOpacity;

    final headerTransform = (_transitioning && !useVertical)
        ? computeDirectionalStaggerTransform(
            progress: progress,
            tierIndex: 0,
            direction: _direction,
            isEntering: isIncoming,
            baseTravelPx: 68.0,
            startDragDx: isIncoming ? 0.0 : _exitStartDragDx,
          )
        : (dx: 0.0, opacity: 1.0);

    final edgeMarginWidth = (widget.width * 0.16).clamp(32.0, 72.0);

    return IgnorePointer(
      key: const ValueKey<String>('player_lyrics_layer'),
      ignoring: !isIncoming || _transitioning,
      child: Opacity(
        opacity: dragOpacity,
        child: Transform.translate(
          offset: Offset(dragDx, verticalDy),
          child: Column(
            children: [
              // Tier 0: Left Priority Toggle (`内嵌优先 / LRC优先`) | Right Font Size (`A- / 18 / A+`)
              Opacity(
                opacity: headerTransform.opacity,
                child: Transform.translate(
                  offset: Offset(headerTransform.dx, 0),
                  child: SizedBox(
                    width: widget.contentWidth,
                    height: 38,
                    child: _buildLyricsTopToolbar(
                      glass: glass,
                      l10n: l10n,
                      priority: priority,
                      activeSource: lyricsState.data?.activeSource,
                      fontSize: fontSize,
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 6),

              // Tiers 1..7: Isolated 5Hz Synchronized Lyrics Viewport (or "...静听松风寒...")
              Expanded(
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    Center(
                      child: SizedBox(
                        width: widget.contentWidth,
                        child: _PlayerLyricsScrollViewport(
                          trackId: widget.trackId,
                          lyrics: lyricsState.data,
                          lyricsLoading: lyricsState.loading,
                          trackSwitchDirection: widget.trackSwitchDirection,
                          fontSize: fontSize,
                          glass: glass,
                          l10n: l10n,
                          transitioning: _transitioning && !useVertical,
                          transitionProgress: progress,
                          transitionDirection: _direction,
                          isEntering: isIncoming,
                          exitStartDragDx: isIncoming ? 0.0 : _exitStartDragDx,
                        ),
                      ),
                    ),
                    // W38: When tap-cover-to-lyrics is enabled, tapping outer left/right edges
                    // returns smoothly back to the album cover without blocking center lyric seek taps.
                    if (widget.tapCoverToggleLyrics) ...[
                      Positioned(
                        left: 0,
                        top: 0,
                        bottom: 0,
                        width: edgeMarginWidth,
                        child: GestureDetector(
                          key: const ValueKey<String>('lyrics_edge_back_left'),
                          behavior: HitTestBehavior.translucent,
                          onTap: () => _triggerVerticalTapToggle(false),
                        ),
                      ),
                      Positioned(
                        right: 0,
                        top: 0,
                        bottom: 0,
                        width: edgeMarginWidth,
                        child: GestureDetector(
                          key: const ValueKey<String>('lyrics_edge_back_right'),
                          behavior: HitTestBehavior.translucent,
                          onTap: () => _triggerVerticalTapToggle(false),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildLyricsTopToolbar({
    required WindChimeGlassTheme glass,
    required WindChimeL10n l10n,
    required LyricsSourcePriorityDto priority,
    required LyricsSourceKindDto? activeSource,
    required double fontSize,
  }) {
    final isEmbeddedFirst = priority == LyricsSourcePriorityDto.embeddedFirst;
    final canDecrease = fontSize > UiPrefsState.minLyricsFontSize + 0.1;
    final canIncrease = fontSize < UiPrefsState.maxLyricsFontSize - 0.1;

    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        // Left: `内嵌优先` / `LRC优先` segmented liquid-glass pill
        WindChimeGlassContainer(
          height: 34,
          borderRadius: BorderRadius.circular(17),
          padding: const EdgeInsets.all(2.5),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              _priorityChip(
                label: l10n.lyricsEmbeddedFirst,
                selected: isEmbeddedFirst,
                isActualActive: activeSource == LyricsSourceKindDto.embedded,
                glass: glass,
                onTap: () {
                  WindChimeHaptics.tap();
                  unawaited(
                    ref
                        .read(uiPrefsProvider.notifier)
                        .setLyricsPriority(LyricsSourcePriorityDto.embeddedFirst),
                  );
                },
              ),
              const SizedBox(width: 2),
              _priorityChip(
                label: l10n.lyricsLrcFirst,
                selected: !isEmbeddedFirst,
                isActualActive: activeSource == LyricsSourceKindDto.lrcFile,
                glass: glass,
                onTap: () {
                  WindChimeHaptics.tap();
                  unawaited(
                    ref
                        .read(uiPrefsProvider.notifier)
                        .setLyricsPriority(LyricsSourcePriorityDto.lrcFirst),
                  );
                },
              ),
            ],
          ),
        ),

        // Right: Font Size Adjuster (`A-` | `18` | `A+`)
        WindChimeGlassContainer(
          height: 34,
          borderRadius: BorderRadius.circular(17),
          padding: const EdgeInsets.symmetric(horizontal: 4),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              WindChimeTactileButton(
                width: 34,
                height: 30,
                minTouchSize: 32,
                borderRadius: BorderRadius.circular(15),
                pressedScale: WindChimeMotion.scaleButtonPress,
                semanticLabel: l10n.lyricsFontSmaller,
                onTap: canDecrease
                    ? () {
                        WindChimeHaptics.tap();
                        unawaited(
                          ref
                              .read(uiPrefsProvider.notifier)
                              .setLyricsFontSize(fontSize - 2.0),
                        );
                      }
                    : null,
                builder: (_, fg, _) => Center(
                  child: Text(
                    'A-',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                      color: canDecrease
                          ? fg
                          : glass.foregroundMutedColor.withValues(alpha: 0.45),
                    ),
                  ),
                ),
              ),
              SizedBox(
                width: 26,
                child: Center(
                  child: Text(
                    '${fontSize.round()}',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                      color: glass.foregroundStrongColor,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ),
              ),
              WindChimeTactileButton(
                width: 34,
                height: 30,
                minTouchSize: 32,
                borderRadius: BorderRadius.circular(15),
                pressedScale: WindChimeMotion.scaleButtonPress,
                semanticLabel: l10n.lyricsFontLarger,
                onTap: canIncrease
                    ? () {
                        WindChimeHaptics.tap();
                        unawaited(
                          ref
                              .read(uiPrefsProvider.notifier)
                              .setLyricsFontSize(fontSize + 2.0),
                        );
                      }
                    : null,
                builder: (_, fg, _) => Center(
                  child: Text(
                    'A+',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                      color: canIncrease
                          ? fg
                          : glass.foregroundMutedColor.withValues(alpha: 0.45),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _priorityChip({
    required String label,
    required bool selected,
    required bool isActualActive,
    required WindChimeGlassTheme glass,
    required VoidCallback onTap,
  }) {
    return WindChimeTactileButton(
      height: 29,
      minTouchSize: 29,
      borderRadius: BorderRadius.circular(14.5),
      pressedScale: WindChimeMotion.scaleButtonPress,
      onTap: onTap,
      builder: (_, fg, _) => AnimatedContainer(
        duration: const Duration(milliseconds: 220),
        curve: Curves.ease,
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(14.5),
          color: selected
              ? glass.accentColor.withValues(alpha: 0.24)
              : Colors.transparent,
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (isActualActive) ...[
              Container(
                width: 5,
                height: 5,
                decoration: BoxDecoration(
                  color: glass.accentColor,
                  shape: BoxShape.circle,
                ),
              ),
              const SizedBox(width: 4),
            ],
            Text(
              label,
              style: TextStyle(
                fontSize: 11.5,
                fontWeight: selected ? FontWeight.w700 : FontWeight.w600,
                color: selected ? glass.accentColor : fg,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Frozen snapshot of the outgoing track's exact lyrics & scroll offset so vertical
/// Next/Prev track-switch transitions start pixel-identical with zero snap or scrambling.
class _OutgoingLyricsSnapshot {
  const _OutgoingLyricsSnapshot({
    required this.lyrics,
    required this.activeIndex,
    required this.scrollOffset,
    required this.seq,
  });

  final TrackLyricsDto? lyrics;
  final int activeIndex;
  final double scrollOffset;
  final int seq;
}

/// Isolated 5Hz consumer for scrolling synchronized lyrics:
///
/// - Pure vertical-only `_scrollController` math (never calls `Scrollable.ensureVisible`).
/// - Constant Element tree shape across idle/transitioning/rolling states (zero completion flash).
/// - Clean unified vertical slide on Next (old UP out, new UP from bottom) & Prev (old DOWN out,
///   new DOWN from top).
/// - Displays "...静听松风寒..." cleanly when a track has no embedded or `.lrc` lyrics.
class _PlayerLyricsScrollViewport extends ConsumerStatefulWidget {
  const _PlayerLyricsScrollViewport({
    required this.trackId,
    required this.lyrics,
    required this.lyricsLoading,
    required this.trackSwitchDirection,
    required this.fontSize,
    required this.glass,
    required this.l10n,
    required this.transitioning,
    required this.transitionProgress,
    required this.transitionDirection,
    required this.isEntering,
    required this.exitStartDragDx,
  });

  final int? trackId;
  final TrackLyricsDto? lyrics;
  final bool lyricsLoading;
  final int trackSwitchDirection;
  final double fontSize;
  final WindChimeGlassTheme glass;
  final WindChimeL10n l10n;
  final bool transitioning;
  final double transitionProgress;
  final int transitionDirection;
  final bool isEntering;
  final double exitStartDragDx;

  @override
  ConsumerState<_PlayerLyricsScrollViewport> createState() =>
      _PlayerLyricsScrollViewportState();
}

class _PlayerLyricsScrollViewportState
    extends ConsumerState<_PlayerLyricsScrollViewport>
    with TickerProviderStateMixin {
  final ScrollController _scrollController = ScrollController();
  final GlobalKey _viewportKey = GlobalKey();
  final Map<int, GlobalKey> _lineKeys = <int, GlobalKey>{};

  late final AnimationController _trackRollCtrl;
  late final AnimationController _fontZoomCtrl;
  double _fontZoomFromScale = 1.0;
  _OutgoingLyricsSnapshot? _exitingSnapshot;
  ScrollController? _outgoingScrollCtrl;
  int _snapshotSeq = 0;
  int _rollDirection = 1;
  bool _trackRolling = false;

  int _lastScrolledIndex = -2;
  int? _lastResolvedTrackId;
  bool _userScrolling = false;
  Timer? _resumeAutoScrollTimer;

  @override
  void initState() {
    super.initState();
    _lastResolvedTrackId = widget.lyrics?.trackId ?? widget.trackId;
    _trackRollCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 380),
    )..addStatusListener((status) {
        if (status == AnimationStatus.completed && mounted) {
          _disposeOutgoingController();
          setState(() {
            _trackRolling = false;
            _exitingSnapshot = null;
          });
        }
      });
    _trackRollCtrl.value = 1.0;

    _fontZoomCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 180),
    )..value = 1.0;

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _scrollToActiveLine(animate: false);
    });
  }

  void _disposeOutgoingController() {
    _outgoingScrollCtrl?.dispose();
    _outgoingScrollCtrl = null;
  }

  @override
  void didUpdateWidget(covariant _PlayerLyricsScrollViewport oldWidget) {
    super.didUpdateWidget(oldWidget);
    final oldLyrics = oldWidget.lyrics;
    final newLyrics = widget.lyrics;
    final nextResolvedId = newLyrics?.trackId ?? widget.trackId;

    // 1. Track switched (once new track's lyrics or empty state has resolved):
    //    Next (+1): old slides UP out, new slides UP from bottom.
    //    Prev (-1): old slides DOWN out, new slides DOWN from top.
    if (!widget.lyricsLoading &&
        nextResolvedId != null &&
        _lastResolvedTrackId != null &&
        nextResolvedId != _lastResolvedTrackId) {
      final oldOffset = _scrollController.hasClients
          ? _scrollController.offset
          : 0.0;
      _disposeOutgoingController();
      _outgoingScrollCtrl = ScrollController(initialScrollOffset: oldOffset);
      _exitingSnapshot = _OutgoingLyricsSnapshot(
        lyrics: oldLyrics,
        activeIndex: _lastScrolledIndex,
        scrollOffset: oldOffset,
        seq: ++_snapshotSeq,
      );
      _rollDirection = widget.trackSwitchDirection < 0 ? -1 : 1;
      _trackRolling = true;
      _trackRollCtrl.forward(from: 0.0);

      _lastResolvedTrackId = nextResolvedId;
      _lineKeys.clear();
      _lastScrolledIndex = -2;
      _userScrolling = false;
      _resumeAutoScrollTimer?.cancel();
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          if (_scrollController.hasClients) {
            _scrollController.jumpTo(0.0);
          }
          _scrollToActiveLine(animate: false);
        }
      });
      return;
    }

    // 2. Same track but lyrics source/list changed (e.g. Embedded <-> LRC priority switch)
    final sourceChanged =
        (!widget.lyricsLoading && nextResolvedId != _lastResolvedTrackId) ||
        oldLyrics?.activeSource != newLyrics?.activeSource ||
        oldLyrics?.lines.length != newLyrics?.lines.length;
    if (sourceChanged) {
      if (!widget.lyricsLoading) {
        _lastResolvedTrackId = nextResolvedId;
      }
      _lineKeys.clear();
      _lastScrolledIndex = -2;
      _userScrolling = false;
      _resumeAutoScrollTimer?.cancel();
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _scrollToActiveLine(animate: false);
      });
      return;
    }

    // 3. Re-entering Lyrics from Cover -> snap scroll to active line before horizontal cascade
    if (!oldWidget.isEntering && widget.isEntering && widget.transitioning) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _scrollToActiveLine(animate: false);
      });
      return;
    }

    // 4. Font size changed (`A-` / `A+`) -> smooth centered visual zoom + instant Y anchor!
    if ((oldWidget.fontSize - widget.fontSize).abs() > 0.1) {
      _fontZoomFromScale = (oldWidget.fontSize / widget.fontSize).clamp(
        0.75,
        1.35,
      );
      _fontZoomCtrl.forward(from: 0.0);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && !_userScrolling) {
          _scrollToActiveLine(animate: false, force: true);
        }
      });
    }
  }

  @override
  void dispose() {
    _resumeAutoScrollTimer?.cancel();
    _disposeOutgoingController();
    _trackRollCtrl.dispose();
    _fontZoomCtrl.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  GlobalKey _keyForIndex(int index) =>
      _lineKeys.putIfAbsent(index, () => GlobalKey());

  void _pauseAutoScrollTemporarily() {
    _userScrolling = true;
    _resumeAutoScrollTimer?.cancel();
    _resumeAutoScrollTimer = Timer(const Duration(milliseconds: 3500), () {
      if (!mounted) return;
      _userScrolling = false;
      _scrollToActiveLine(animate: true, force: true);
    });
  }

  /// Pure vertical-only centering using our own `_scrollController` — NEVER calls
  /// `Scrollable.ensureVisible` so outer `PageView` horizontal geometry can NEVER shift!
  void _scrollToIndex(int targetIdx, {required bool animate}) {
    if (!_scrollController.hasClients) return;
    final itemCtx = _lineKeys[targetIdx]?.currentContext;
    final viewportCtx = _viewportKey.currentContext;
    if (itemCtx == null || viewportCtx == null) return;

    final itemBox = itemCtx.findRenderObject() as RenderBox?;
    final viewportBox = viewportCtx.findRenderObject() as RenderBox?;
    if (itemBox == null ||
        viewportBox == null ||
        !itemBox.hasSize ||
        !viewportBox.hasSize) {
      return;
    }

    final itemTopInViewport = itemBox
        .localToGlobal(Offset.zero, ancestor: viewportBox)
        .dy;
    final itemCenterY = itemTopInViewport + itemBox.size.height * 0.5;
    final desiredCenterY = viewportBox.size.height * 0.44;
    final deltaY = itemCenterY - desiredCenterY;

    final pos = _scrollController.position;
    final targetOffset = (pos.pixels + deltaY).clamp(
      pos.minScrollExtent,
      pos.maxScrollExtent,
    );
    _lastScrolledIndex = targetIdx;

    if ((targetOffset - pos.pixels).abs() < 1.0) return;

    if (animate) {
      unawaited(
        _scrollController.animateTo(
          targetOffset,
          duration: const Duration(milliseconds: 340),
          curve: Curves.easeOutCubic,
        ),
      );
    } else {
      _scrollController.jumpTo(targetOffset);
    }
  }

  void _scrollToActiveLine({required bool animate, bool force = false}) {
    final lyrics = widget.lyrics;
    if (lyrics == null || !lyrics.isSynced || lyrics.lines.isEmpty) return;
    final posMs = ref.read(playbackPositionProvider).positionMs;
    final idx = findActiveLyricIndex(lyrics.lines, posMs);
    final targetIdx = idx < 0 ? 0 : idx;
    if (!force && targetIdx == _lastScrolledIndex) return;
    _scrollToIndex(targetIdx, animate: animate);
  }

  @override
  Widget build(BuildContext context) {
    final lyrics = widget.lyrics;
    final bool isSynced = lyrics?.isSynced ?? false;
    final List<LyricLineDto> lines = lyrics?.lines ?? const [];

    final positionMs = isSynced
        ? ref.watch(playbackPositionProvider.select((s) => s.positionMs))
        : 0;
    final activeIndex = isSynced
        ? findActiveLyricIndex(lines, positionMs)
        : -1;

    if (isSynced && lines.isNotEmpty && !_userScrolling) {
      final target = activeIndex < 0 ? 0 : activeIndex;
      if (target != _lastScrolledIndex) {
        final shouldAnimate = _lastScrolledIndex >= 0 && !_trackRolling;
        _lastScrolledIndex = target;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && !_userScrolling) {
            _scrollToIndex(target, animate: shouldAnimate);
          }
        });
      }
    }

    final int windowAnchor = activeIndex >= 0 ? activeIndex : 0;
    final int windowStart = math.max(0, windowAnchor - 2);

    return LayoutBuilder(
      builder: (context, constraints) {
        final viewportH = constraints.maxHeight;
        final padV = (viewportH * 0.38).clamp(48.0, 160.0);
        // Full 100% viewport-height lockstep reel: |inDy - outDy| == viewportH at every frame!
        final rollTravel = viewportH > 0 ? viewportH : 360.0;

        return ClipRect(
          child: WindChimeFeatherMask(
            preset: WindChimeFeatherPreset.vertical25,
            child: AnimatedBuilder(
              animation: _trackRollCtrl,
              builder: (context, _) {
                final rollProgress = _trackRolling ? _trackRollCtrl.value : 1.0;
                final incomingRoll = _trackRolling
                    ? computeTrackRollTransform(
                        progress: rollProgress,
                        trackDirection: _rollDirection,
                        isEntering: true,
                        travelPx: rollTravel,
                      )
                    : (dy: 0.0, opacity: 1.0);

                return Stack(
                  fit: StackFit.expand,
                  children: [
                    // Outgoing previous-track lyrics sliding cleanly as ONE coherent plane:
                    // Next (+1): UP out (0 -> -viewportH); Prev (-1): DOWN out (0 -> +viewportH).
                    if (_trackRolling && _exitingSnapshot != null)
                      _buildOutgoingPlane(
                        snapshot: _exitingSnapshot!,
                        padV: padV,
                        rollProgress: rollProgress,
                        rollTravel: rollTravel,
                      ),

                    // Active incoming/steady lyrics plane (constant Element shape -> ZERO flash!):
                    // Next (+1): UP from bottom (+viewportH -> 0); Prev (-1): DOWN from top (-viewportH -> 0).
                    Opacity(
                      key: const ValueKey<String>('lyrics_active_plane'),
                      opacity: incomingRoll.opacity,
                      child: Transform.translate(
                        offset: Offset(0, incomingRoll.dy),
                        child: AnimatedBuilder(
                          animation: _fontZoomCtrl,
                          builder: (context, child) {
                            final zoomT = Curves.easeOutCubic.transform(
                              _fontZoomCtrl.value,
                            );
                            final scale =
                                lerpDouble(_fontZoomFromScale, 1.0, zoomT) ??
                                1.0;
                            return Transform.scale(
                              scale: scale,
                              alignment: const Alignment(0, -0.12),
                              child: child,
                            );
                          },
                          child: SizedBox.expand(
                            key: _viewportKey,
                            child: lines.isEmpty
                                ? _buildEmptyPlaceholder(
                                    glass: widget.glass,
                                    l10n: widget.l10n,
                                    fontSize: widget.fontSize,
                                    useHorizontalStagger: widget.transitioning,
                                  )
                                : NotificationListener<UserScrollNotification>(
                                    onNotification: (notification) {
                                      if (notification.direction !=
                                          ScrollDirection.idle) {
                                        _pauseAutoScrollTemporarily();
                                      }
                                      return false;
                                    },
                                    child: SingleChildScrollView(
                                      controller: _scrollController,
                                      physics: const BouncingScrollPhysics(
                                        parent: AlwaysScrollableScrollPhysics(),
                                      ),
                                      padding: EdgeInsets.symmetric(
                                        vertical: padV,
                                        horizontal: 8,
                                      ),
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.center,
                                        children: [
                                          if (!isSynced)
                                            Padding(
                                              padding: const EdgeInsets.only(
                                                bottom: 12,
                                              ),
                                              child: Text(
                                                widget.l10n.lyricsUnsyncedHint,
                                                style: TextStyle(
                                                  fontSize: 11.5,
                                                  fontWeight: FontWeight.w600,
                                                  color: widget
                                                      .glass
                                                      .foregroundMutedColor,
                                                ),
                                              ),
                                            ),
                                          for (int i = 0; i < lines.length; i++)
                                            _buildLyricRow(
                                              index: i,
                                              line: lines[i],
                                              isSynced: isSynced,
                                              isActive:
                                                  isSynced && i == activeIndex,
                                              visualRank: (i - windowStart + 1)
                                                  .clamp(1, 7),
                                            ),
                                        ],
                                      ),
                                    ),
                                  ),
                          ),
                        ),
                      ),
                    ),
                  ],
                );
              },
            ),
          ),
        );
      },
    );
  }

  Widget _buildOutgoingPlane({
    required _OutgoingLyricsSnapshot snapshot,
    required double padV,
    required double rollProgress,
    required double rollTravel,
  }) {
    final t = computeTrackRollTransform(
      progress: rollProgress,
      trackDirection: _rollDirection,
      isEntering: false,
      travelPx: rollTravel,
    );
    final oldLines = snapshot.lyrics?.lines ?? const [];
    final oldSynced = snapshot.lyrics?.isSynced ?? false;

    return IgnorePointer(
      key: ValueKey<String>('lyrics_outgoing_plane_${snapshot.seq}'),
      child: Opacity(
        opacity: t.opacity,
        child: Transform.translate(
          offset: Offset(0, t.dy),
          child: RepaintBoundary(
            child: oldLines.isEmpty
                ? _buildEmptyPlaceholder(
                    glass: widget.glass,
                    l10n: widget.l10n,
                    fontSize: widget.fontSize,
                    useHorizontalStagger: false,
                  )
                : SingleChildScrollView(
                    controller: _outgoingScrollCtrl,
                    physics: const NeverScrollableScrollPhysics(),
                    padding: EdgeInsets.symmetric(
                      vertical: padV,
                      horizontal: 8,
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.center,
                      children: [
                        if (!oldSynced)
                          Padding(
                            padding: const EdgeInsets.only(bottom: 12),
                            child: Text(
                              widget.l10n.lyricsUnsyncedHint,
                              style: TextStyle(
                                fontSize: 11.5,
                                fontWeight: FontWeight.w600,
                                color: widget.glass.foregroundMutedColor,
                              ),
                            ),
                          ),
                        for (int i = 0; i < oldLines.length; i++)
                          _buildStaticRowText(
                            line: oldLines[i],
                            isSynced: oldSynced,
                            isActive: oldSynced && i == snapshot.activeIndex,
                          ),
                      ],
                    ),
                  ),
          ),
        ),
      ),
    );
  }

  /// Centered poetic placeholder ("...静听松风寒...") shown whenever a track has no lyrics.
  Widget _buildEmptyPlaceholder({
    required WindChimeGlassTheme glass,
    required WindChimeL10n l10n,
    required double fontSize,
    required bool useHorizontalStagger,
  }) {
    final hTransform = useHorizontalStagger
        ? computeDirectionalStaggerTransform(
            progress: widget.transitionProgress,
            tierIndex: 2,
            direction: widget.transitionDirection,
            isEntering: widget.isEntering,
            baseTravelPx: 74.0,
            startDragDx: widget.exitStartDragDx,
          )
        : (dx: 0.0, opacity: 1.0);

    return Opacity(
      opacity: hTransform.opacity,
      child: Transform.translate(
        offset: Offset(hTransform.dx, 0),
        child: Center(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20),
            child: Text(
              l10n.lyricsEmptyPlaceholder,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: fontSize,
                height: 1.45,
                letterSpacing: 1.6,
                fontWeight: FontWeight.w500,
                color: glass.foregroundColor.withValues(alpha: 0.72),
                shadows: [
                  Shadow(
                    color: Colors.black.withValues(
                      alpha: glass.isLightCover ? 0.10 : 0.28,
                    ),
                    blurRadius: glass.isLightCover ? 4 : 8,
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildStaticRowText({
    required LyricLineDto line,
    required bool isSynced,
    required bool isActive,
  }) {
    final glass = widget.glass;
    final fontSize = widget.fontSize;
    final Color textColor = !isSynced
        ? glass.foregroundStrongColor.withValues(alpha: 0.90)
        : (isActive
              ? glass.accentColor
              : glass.foregroundColor.withValues(alpha: 0.56));
    final Color transColor = !isSynced
        ? glass.foregroundColor.withValues(alpha: 0.72)
        : (isActive
              ? glass.accentColor.withValues(alpha: 0.85)
              : glass.foregroundMutedColor.withValues(alpha: 0.52));

    return Container(
      width: double.infinity,
      padding: EdgeInsets.symmetric(
        vertical: (fontSize * 0.42).clamp(6.0, 12.0),
        horizontal: 6,
      ),
      child: Transform.scale(
        scale: isActive ? 1.04 : 1.0,
        alignment: Alignment.center,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              line.text,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: fontSize,
                height: 1.38,
                fontWeight: isActive ? FontWeight.w700 : FontWeight.w500,
                color: textColor,
                shadows: isActive
                    ? [
                        Shadow(
                          color: Colors.black.withValues(
                            alpha: glass.isLightCover ? 0.14 : 0.30,
                          ),
                          blurRadius: glass.isLightCover ? 4 : 8,
                        ),
                      ]
                    : null,
              ),
            ),
            if (line.translation != null && line.translation!.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 3),
                child: Text(
                  line.translation!,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: (fontSize * 0.78).clamp(11.0, 22.0),
                    height: 1.32,
                    fontWeight: isActive ? FontWeight.w600 : FontWeight.w400,
                    color: transColor,
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildLyricRow({
    required int index,
    required LyricLineDto line,
    required bool isSynced,
    required bool isActive,
    required int visualRank,
  }) {
    final glass = widget.glass;
    final fontSize = widget.fontSize;

    final Color textColor = !isSynced
        ? glass.foregroundStrongColor.withValues(alpha: 0.90)
        : (isActive
              ? glass.accentColor
              : glass.foregroundColor.withValues(alpha: 0.56));
    final Color transColor = !isSynced
        ? glass.foregroundColor.withValues(alpha: 0.72)
        : (isActive
              ? glass.accentColor.withValues(alpha: 0.85)
              : glass.foregroundMutedColor.withValues(alpha: 0.52));

    final hTransform = widget.transitioning
        ? computeDirectionalStaggerTransform(
            progress: widget.transitionProgress,
            tierIndex: visualRank,
            direction: widget.transitionDirection,
            isEntering: widget.isEntering,
            baseTravelPx: 74.0,
            startDragDx: widget.exitStartDragDx,
          )
        : (dx: 0.0, opacity: 1.0);

    // Keep Element tree structure 100% INVARIANT across idle <-> transitioning so Flutter
    // NEVER unmounts/remounts row children when horizontal transition finishes (ZERO flash!).
    // `key: _keyForIndex(index)` sits on the outer un-transformed layout container for exact Y.
    return SizedBox(
      key: _keyForIndex(index),
      width: double.infinity,
      child: Opacity(
        opacity: hTransform.opacity,
        child: Transform.translate(
          offset: Offset(hTransform.dx, 0),
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: (isSynced && line.timeMs != null)
                ? () {
                    WindChimeHaptics.tap();
                    _userScrolling = false;
                    _resumeAutoScrollTimer?.cancel();
                    _lastScrolledIndex = index;
                    _scrollToIndex(index, animate: true);
                    final rawTarget = line.timeMs!.toInt();
                    final lines = widget.lyrics?.lines ?? const [];
                    final nextLineMs = (index + 1 < lines.length)
                        ? lines[index + 1].timeMs?.toInt()
                        : null;
                    final dur = ref.read(playbackPositionProvider).durationMs;
                    // +120ms bounded nudge clears 4096-sample FLAC frame alignment (~93ms)
                    // while strictly staying before the next lyric timestamp (zero bounce-back).
                    int maxSafe = dur > 0 ? dur : (rawTarget + 120);
                    if (nextLineMs != null && nextLineMs > rawTarget) {
                      maxSafe = math.min(
                        maxSafe,
                        math.max(rawTarget, nextLineMs - 40),
                      );
                    }
                    final seekTarget = (rawTarget + 120)
                        .clamp(rawTarget, math.max(rawTarget, maxSafe))
                        .toInt();
                    unawaited(
                      ref.read(engineControllerProvider).seekAndSync(seekTarget),
                    );
                  }
                : null,
            child: Container(
              width: double.infinity,
              padding: EdgeInsets.symmetric(
                vertical: (fontSize * 0.42).clamp(6.0, 12.0),
                horizontal: 6,
              ),
              child: AnimatedScale(
                scale: isActive ? 1.04 : 1.0,
                duration: const Duration(milliseconds: 220),
                curve: Curves.easeOutCubic,
                alignment: Alignment.center,
                child: TweenAnimationBuilder<Color?>(
                  tween: ColorTween(begin: textColor, end: textColor),
                  duration: const Duration(milliseconds: 200),
                  curve: Curves.ease,
                  builder: (_, animColor, _) {
                    final resolvedColor = animColor ?? textColor;
                    return Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          line.text,
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            fontSize: fontSize,
                            height: 1.38,
                            fontWeight: isActive
                                ? FontWeight.w700
                                : FontWeight.w500,
                            color: resolvedColor,
                            shadows: isActive
                                ? [
                                    Shadow(
                                      color: Colors.black.withValues(
                                        alpha: glass.isLightCover ? 0.14 : 0.30,
                                      ),
                                      blurRadius: glass.isLightCover ? 4 : 8,
                                    ),
                                  ]
                                : null,
                          ),
                        ),
                        if (line.translation != null &&
                            line.translation!.isNotEmpty)
                          Padding(
                            padding: const EdgeInsets.only(top: 3),
                            child: Text(
                              line.translation!,
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                fontSize: (fontSize * 0.78).clamp(11.0, 22.0),
                                height: 1.32,
                                fontWeight: isActive
                                    ? FontWeight.w600
                                    : FontWeight.w400,
                                color: transColor,
                              ),
                            ),
                          ),
                      ],
                    );
                  },
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
