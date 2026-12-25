import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' show lerpDouble;

import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:windchime/core/l10n/windchime_l10n.dart';
import 'package:windchime/core/platform/windchime_haptics.dart';
import 'package:windchime/core/state/windchime_state.dart';
import 'package:windchime/src/rust/api/dto.dart';
import 'package:windchime/ui/fluid_ui/features/player/vinyl_cover_disc.dart';
import 'package:windchime/ui/fluid_ui/theme/windchime_glass_theme.dart';
import 'package:windchime/ui/fluid_ui/theme/windchime_motion.dart';
import 'package:windchime/ui/fluid_ui/widgets/feather_mask.dart';
import 'package:windchime/ui/fluid_ui/widgets/glass_container.dart';
import 'package:windchime/ui/fluid_ui/widgets/tactile_glass_button.dart';

/// Silky fluid deceleration curve (zero sticky pause, zero rubbery overshoot).
const Curve _kFluidDecelCurve = Cubic(0.22, 1.0, 0.36, 1.0);

/// Ultra-silky expo-out glide curve for horizontal lyrics cascade (zero stiffness).
const Curve _kSilkExpoOutCurve = Cubic(0.16, 1.0, 0.30, 1.0);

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

/// Computes horizontal directional staggered offset & opacity for Cover <-> Lyrics and
/// Lyrics-mode horizontal track switching:
///
/// - `direction == +1` (user swiped LEFT / Next track): outgoing glides smoothly LEFT
///   (`-dx`, continuing from exact 1:1 release offset [startDragDx] with zero rebound),
///   incoming cascades in tier-by-tier from RIGHT to LEFT (`+dx -> 0`).
/// - `direction == -1` (user swiped RIGHT / Previous track): outgoing glides smoothly RIGHT
///   (`+dx`), incoming cascades in tier-by-tier from LEFT to RIGHT (`-dx -> 0`).
({double dx, double opacity}) computeDirectionalStaggerTransform({
  required double progress,
  required int tierIndex,
  required int direction,
  required bool isEntering,
  double baseTravelPx = 76.0,
  double startDragDx = 0.0,
  double staggerStep = 0.055,
}) {
  final dir = direction < 0 ? -1.0 : 1.0;
  final rank = tierIndex.clamp(0, 7);
  final p = progress.clamp(0.0, 1.0);
  final step = staggerStep.clamp(0.0, 0.11);

  if (isEntering) {
    final start = (0.05 + rank * step).clamp(0.0, 0.42);
    final span = (1.0 - start).clamp(0.46, 0.92);
    final end = (start + span).clamp(0.58, 1.0);
    final localT = ((p - start) / (end - start)).clamp(0.0, 1.0);
    final easedPos = _kSilkExpoOutCurve.transform(localT);
    final fadeEnd = (start + span * 0.50).clamp(start + 0.08, 1.0);
    final fadeT = ((p - start) / (fadeEnd - start)).clamp(0.0, 1.0);
    final opacity = Curves.easeOutCubic.transform(fadeT).clamp(0.0, 1.0);
    final travel = baseTravelPx + rank * (step > 0.001 ? 14.0 : 0.0);
    return (dx: dir * travel * (1.0 - easedPos), opacity: opacity);
  } else {
    final outStep = step * 0.50;
    final start = (rank * outStep).clamp(0.0, 0.22);
    final end = (start + 0.48).clamp(0.42, 0.72);
    final localT = ((p - start) / (end - start)).clamp(0.0, 1.0);
    // Smooth fluid velocity continuation with zero abrupt pop!
    final eased = Curves.easeOutCubic.transform(localT);
    final targetDx =
        -dir * (baseTravelPx + 84.0 + rank * (step > 0.001 ? 10.0 : 0.0) + startDragDx.abs() * 0.45);
    return (
      dx: startDragDx + (targetDx - startDragDx) * eased,
      opacity: (1.0 - Curves.easeOut.transform(localT)).clamp(0.0, 1.0),
    );
  }
}

/// Preserved pure lockstep vertical reel transform math helper.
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
    final fadeT = (p / 0.72).clamp(0.0, 1.0);
    return (
      dy: -dir * travelPx * eased,
      opacity: (1.0 - Curves.easeOut.transform(fadeT)).clamp(0.0, 1.0),
    );
  } else {
    final fadeT = ((p - 0.08) / 0.50).clamp(0.0, 1.0);
    return (
      dy: dir * travelPx * (1.0 - eased),
      opacity: Curves.easeOut.transform(fadeT).clamp(0.0, 1.0),
    );
  }
}

/// Derives the 720px cached medium cover path from a queue item's 128px thumb path
/// (written atomically together by `windchime_visual`).
String? _deriveMediumCoverPath(String? thumbPath) {
  if (thumbPath == null || thumbPath.isEmpty) return null;
  if (thumbPath.contains('/thumb/')) {
    return thumbPath.replaceFirst('/thumb/', '/medium/');
  }
  if (thumbPath.contains('\\thumb\\')) {
    return thumbPath.replaceFirst('\\thumb\\', '\\medium\\');
  }
  return thumbPath;
}

/// Upper 50% Player Stage switching between the rotating Vinyl Album Cover and the
/// Liquid Glass Synchronized Lyrics view with 1:1 finger-following horizontal track switches.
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
  late final AnimationController _coverSlideCtrl;
  final ValueNotifier<double> _activeVinylAngleSpy = ValueNotifier<double>(0.0);

  late bool _currentShowLyrics;
  bool _fromShowLyrics = false;
  bool _transitioning = false;
  bool _verticalTapTransition = false;
  int _direction = 1;

  // Cover disc-slide track-switch state (zero Element unmount, zero angle/shape jump!)
  String? _outgoingCoverPath;
  int? _outgoingTrackId;
  bool _outgoingWasPlaying = false;
  double _outgoingCoverAngleDeg = 0.0;
  int _coverSlideDir = 1;
  double _coverExitStartDx = 0.0;
  double _coverIncomingStartDx = 0.0;
  bool _coverSliding = false;
  bool _pendingCoverSwipeSwitch = false;
  int? _pendingCoverSwipeSourceTrackId;
  String? _coverIncomingPeekPath;
  int? _coverIncomingPeekTrackId;
  Timer? _pendingCoverFallbackTimer;

  // Optimistic lyrics horizontal swipe trigger forwarded to viewport (zero rebound!)
  int _optimisticLyricsSwipeSeq = 0;
  int _optimisticLyricsSwipeDir = 1;
  double _optimisticLyricsSwipeStartDx = 0.0;

  double _dragRawDx = 0.0;
  double _dragVisualDx = 0.0;
  double _dragResetStartDx = 0.0;
  double _exitStartDragDx = 0.0;
  double _verticalDragDy = 0.0;
  bool _isDragging = false;

  double get _coverTravelPx => math.max(widget.width * 0.92, widget.coverSize + 36.0);

  @override
  void initState() {
    super.initState();
    _currentShowLyrics = widget.showLyrics;
    _fromShowLyrics = widget.showLyrics;
    _direction = widget.transitionDirection < 0 ? -1 : 1;

    _transitionCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 380),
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
      duration: const Duration(milliseconds: 220),
    )..addListener(() {
        if (!mounted || _isDragging || _transitioning || _coverSliding) return;
        final t = _kFluidDecelCurve.transform(_dragResetCtrl.value);
        setState(() {
          _dragVisualDx = _dragResetStartDx * (1.0 - t);
        });
      });

    _coverSlideCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 320),
    )..addStatusListener((status) {
        if (status == AnimationStatus.completed && mounted) {
          setState(() {
            _coverSliding = false;
            _outgoingCoverPath = null;
            _outgoingTrackId = null;
            _outgoingWasPlaying = false;
            _outgoingCoverAngleDeg = 0.0;
            _coverExitStartDx = 0.0;
            _coverIncomingStartDx = 0.0;
            if (!_pendingCoverSwipeSwitch) {
              _coverIncomingPeekPath = null;
              _coverIncomingPeekTrackId = null;
            }
          });
        }
      });
    _coverSlideCtrl.value = 1.0;
  }

  ({int trackId, String? coverPath})? _resolveAdjacentTrack(int dir) {
    final playMode = ref.read(playbackProvider.select((s) => s.playMode));
    if (playMode == PlayModeDto.shuffle) return null;
    final queue = ref.read(queueProvider);
    final cur = queue.currentIndex;
    final total = queue.totalCount;
    if (cur == null || total <= 1) return null;

    int? nextIdx;
    if (dir >= 0) {
      if (cur + 1 < total) {
        nextIdx = cur + 1;
      } else if (playMode == PlayModeDto.listLoop ||
          playMode == PlayModeDto.singleLoop) {
        nextIdx = 0;
      }
    } else {
      if (cur - 1 >= 0) {
        nextIdx = cur - 1;
      } else if (playMode == PlayModeDto.listLoop ||
          playMode == PlayModeDto.singleLoop) {
        nextIdx = total - 1;
      }
    }
    if (nextIdx == null) return null;
    final item = queue.loadedItems[nextIdx];
    if (item == null) return null;
    return (
      trackId: item.trackId,
      coverPath: _deriveMediumCoverPath(item.thumbCoverPath),
    );
  }

  @override
  void didUpdateWidget(covariant WindChimePlayerCoverLyricsStage oldWidget) {
    super.didUpdateWidget(oldWidget);
    // Track switched (confirmed from Rust)
    if (oldWidget.trackId != null &&
        widget.trackId != null &&
        oldWidget.trackId != widget.trackId) {
      _pendingCoverFallbackTimer?.cancel();
      if (_pendingCoverSwipeSwitch) {
        // Optimistic swipe slide is already gliding smoothly from exact finger offset —
        // seamlessly promote real track without restarting the animation (ZERO hitch!).
        setState(() {
          _pendingCoverSwipeSwitch = false;
          _pendingCoverSwipeSourceTrackId = null;
          _coverIncomingPeekPath = null;
          _coverIncomingPeekTrackId = null;
        });
      } else {
        // Triggered via Prev/Next buttons or natural auto-advance
        _dragResetCtrl.stop();
        final dir = widget.trackSwitchDirection < 0 ? -1 : 1;
        final travel = _coverTravelPx;
        setState(() {
          _outgoingCoverPath = oldWidget.coverPath;
          _outgoingTrackId = oldWidget.trackId;
          _outgoingWasPlaying = oldWidget.isPlaying;
          _outgoingCoverAngleDeg = _activeVinylAngleSpy.value;
          _coverSlideDir = dir;
          _coverExitStartDx = _dragVisualDx;
          _coverIncomingStartDx = dir * travel + _dragVisualDx;
          _coverIncomingPeekPath = null;
          _coverIncomingPeekTrackId = null;
          _coverSliding = true;
          _dragRawDx = 0.0;
          _dragVisualDx = 0.0;
          _isDragging = false;
        });
        _coverSlideCtrl
          ..duration = const Duration(milliseconds: 320)
          ..forward(from: 0.0);
      }
    }
    if (oldWidget.showLyrics != widget.showLyrics) {
      _dragResetCtrl.stop();
      setState(() {
        _fromShowLyrics = _currentShowLyrics;
        _currentShowLyrics = widget.showLyrics;
        _direction = widget.transitionDirection < 0 ? -1 : 1;
        _transitioning = true;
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
    _pendingCoverFallbackTimer?.cancel();
    _transitionCtrl.dispose();
    _dragResetCtrl.dispose();
    _coverSlideCtrl.dispose();
    _activeVinylAngleSpy.dispose();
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
    if (_coverSliding) {
      // Allow uninterrupted rapid re-grab mid-slide!
      _coverSlideCtrl.stop();
      _pendingCoverFallbackTimer?.cancel();
      _coverSliding = false;
      _outgoingCoverPath = null;
      _outgoingTrackId = null;
      _pendingCoverSwipeSwitch = false;
      _coverIncomingPeekPath = null;
      _coverIncomingPeekTrackId = null;
    }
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
      // True 1:1 finger tracking (zero rubbery damping or lag!)
      _dragVisualDx = _dragRawDx.clamp(-widget.width, widget.width);
    });
  }

  void _onHorizontalDragEnd(DragEndDetails details) {
    if (!_isDragging) return;
    final velocity = details.primaryVelocity ?? 0.0;
    final rawDx = _dragRawDx;
    final releaseDx = _dragVisualDx;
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

    if (widget.onRequestSwitchTrack != null) {
      WindChimeHaptics.tap();

      if (!_currentShowLyrics && widget.trackId != null) {
        // Optimistic immediate sleeve-slide from exact release pixel offset (ZERO rebound!)
        final travel = _coverTravelPx;
        final adjacent = _resolveAdjacentTrack(dir);
        final remainingRatio = ((travel - releaseDx.abs()) / travel).clamp(
          0.25,
          1.0,
        );
        final velocityFactor = (velocity.abs() / 1600.0).clamp(0.0, 0.35);
        final durMs = ((310 * remainingRatio) * (1.0 - velocityFactor))
            .round()
            .clamp(190, 320);

        _pendingCoverFallbackTimer?.cancel();
        setState(() {
          _outgoingCoverPath = widget.coverPath;
          _outgoingTrackId = widget.trackId;
          _outgoingWasPlaying = widget.isPlaying;
          _outgoingCoverAngleDeg = _activeVinylAngleSpy.value;
          _coverSlideDir = dir;
          _coverExitStartDx = releaseDx;
          _coverIncomingStartDx = dir * travel + releaseDx;
          _coverIncomingPeekPath = adjacent?.coverPath;
          _coverIncomingPeekTrackId = adjacent?.trackId;
          _coverSliding = true;
          _pendingCoverSwipeSwitch = true;
          _pendingCoverSwipeSourceTrackId = widget.trackId;
          _dragVisualDx = 0.0;
        });
        _coverSlideCtrl
          ..duration = Duration(milliseconds: durMs)
          ..forward(from: 0.0);

        // Safety fallback if queue couldn't advance (e.g. 1-song sequential end)
        _pendingCoverFallbackTimer = Timer(
          const Duration(milliseconds: 450),
          () {
            if (!mounted) return;
            if (_pendingCoverSwipeSwitch &&
                widget.trackId == _pendingCoverSwipeSourceTrackId) {
              setState(() {
                _pendingCoverSwipeSwitch = false;
                _pendingCoverSwipeSourceTrackId = null;
                _coverIncomingPeekPath = null;
                _coverIncomingPeekTrackId = null;
                _coverSliding = false;
                _outgoingCoverPath = null;
                _outgoingTrackId = null;
              });
            }
          },
        );
      } else if (_currentShowLyrics && widget.trackId != null) {
        // Optimistic immediate lyrics horizontal staggered departure (ZERO rebound!)
        setState(() {
          _optimisticLyricsSwipeSeq++;
          _optimisticLyricsSwipeDir = dir;
          _optimisticLyricsSwipeStartDx = releaseDx;
          _dragVisualDx = 0.0;
        });
      } else {
        setState(() => _dragVisualDx = 0.0);
      }

      widget.onRequestSwitchTrack?.call(dir);
      return;
    }

    // Fallback (standalone tests without switch callback)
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

  void _onVerticalDragStart(DragStartDetails details) {
    _verticalDragDy = 0.0;
  }

  void _onVerticalDragUpdate(DragUpdateDetails details) {
    _verticalDragDy += details.delta.dy;
  }

  void _onVerticalDragEnd(DragEndDetails details) {
    final vel = details.primaryVelocity ?? 0.0;
    final dy = _verticalDragDy;
    _verticalDragDy = 0.0;
    if (!_currentShowLyrics && (dy <= -36.0 || vel <= -200.0)) {
      _triggerVerticalTapToggle(true);
    } else if (_currentShowLyrics && (dy >= 40.0 || vel >= 220.0)) {
      _triggerVerticalTapToggle(false);
    }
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
        (s) => (
          priority: s.lyricsPriority,
          fontSize: s.lyricsFontSize,
          animSpeed: s.lyricsAnimSpeed,
          lineStaggerMs: s.lyricsLineStaggerMs,
        ),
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
      onVerticalDragStart: !_currentShowLyrics ? _onVerticalDragStart : null,
      onVerticalDragUpdate: !_currentShowLyrics ? _onVerticalDragUpdate : null,
      onVerticalDragEnd: !_currentShowLyrics ? _onVerticalDragEnd : null,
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
                      lyricsAnimSpeed: prefs.animSpeed,
                      lyricsLineStaggerMs: prefs.lineStaggerMs,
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
    double stageDx = 0.0;
    double stageDy = 0.0;
    double stageScale = 1.0;
    double stageOpacity = 1.0;

    if (_transitioning) {
      if (_verticalTapTransition) {
        if (isIncoming) {
          final localT = ((progress - 0.06) / 0.94).clamp(0.0, 1.0);
          final eased = _kFluidDecelCurve.transform(localT);
          final fadeT = ((progress - 0.06) / 0.36).clamp(0.0, 1.0);
          stageDy = -widget.height * 0.55 * (1.0 - eased);
          stageScale = 0.93 + 0.07 * eased;
          stageOpacity = Curves.easeOut.transform(fadeT).clamp(0.0, 1.0);
        } else {
          final localT = (progress / 0.52).clamp(0.0, 1.0);
          final eased = Curves.easeOutCubic.transform(localT);
          stageDy = -widget.height * 0.72 * eased;
          stageScale = 1.0 - 0.08 * eased;
          stageOpacity = (1.0 - eased).clamp(0.0, 1.0);
        }
      } else {
        final dir = _direction < 0 ? -1.0 : 1.0;
        if (isIncoming) {
          final localT = ((progress - 0.10) / 0.90).clamp(0.0, 1.0);
          final easedPos = _kFluidDecelCurve.transform(localT);
          final fadeT = ((progress - 0.10) / 0.34).clamp(0.0, 1.0);
          stageDx = dir * widget.width * 0.50 * (1.0 - easedPos);
          stageScale = 0.94 + 0.06 * easedPos;
          stageOpacity = Curves.easeOut.transform(fadeT).clamp(0.0, 1.0);
        } else {
          final localT = (progress / 0.38).clamp(0.0, 1.0);
          final eased = Curves.easeOutCubic.transform(localT);
          final targetDx =
              -dir * (widget.width * 0.62 + _exitStartDragDx.abs() * 0.35);
          final startOpacity =
              (1.0 - (_exitStartDragDx.abs() / widget.width) * 0.45).clamp(
                0.45,
                1.0,
              );
          stageDx = _exitStartDragDx + (targetDx - _exitStartDragDx) * eased;
          stageScale = 1.0 - 0.06 * eased;
          stageOpacity = (startOpacity * (1.0 - eased)).clamp(0.0, 1.0);
        }
      }
    }

    final double travel = _coverTravelPx;
    final bool liveDraggingCover =
        !_transitioning && !_currentShowLyrics && !_coverSliding && _dragVisualDx.abs() > 0.5;
    final int liveDragDir = _dragVisualDx < 0 ? 1 : -1;
    final ({int trackId, String? coverPath})? liveDragPeek =
        liveDraggingCover ? _resolveAdjacentTrack(liveDragDir) : null;

    // During optimistic swipe slide before Rust confirms trackId, show peek artwork in
    // the incoming slot (or keep invisible briefly in Shuffle mode) so old cover never duplicates!
    final bool waitingShuffleConfirm =
        _coverSliding && _pendingCoverSwipeSwitch && _coverIncomingPeekTrackId == null;
    final String? effectiveActiveCoverPath =
        (_coverSliding && _pendingCoverSwipeSwitch && _coverIncomingPeekTrackId != null)
            ? _coverIncomingPeekPath
            : widget.coverPath;
    final int? effectiveActiveTrackId =
        (_coverSliding && _pendingCoverSwipeSwitch && _coverIncomingPeekTrackId != null)
            ? _coverIncomingPeekTrackId
            : widget.trackId;

    return IgnorePointer(
      key: const ValueKey<String>('player_cover_layer'),
      ignoring: !isIncoming || _transitioning,
      child: Opacity(
        opacity: stageOpacity.clamp(0.0, 1.0),
        child: Transform.translate(
          offset: Offset(stageDx, stageDy),
          child: Transform.scale(
            scale: stageScale,
            child: AnimatedBuilder(
              animation: _coverSlideCtrl,
              builder: (context, activeDiscChild) {
                double activeDx = 0.0;
                double activeOpacity = 1.0;
                double outDx = 0.0;
                double outOpacity = 0.0;

                if (_coverSliding && _outgoingTrackId != null) {
                  final rawT = _coverSlideCtrl.value.clamp(0.0, 1.0);
                  final eased = _kFluidDecelCurve.transform(rawT);
                  final dir = _coverSlideDir < 0 ? -1.0 : 1.0;
                  outDx =
                      _coverExitStartDx + (-dir * travel - _coverExitStartDx) * eased;
                  outOpacity = (1.0 - Curves.easeIn.transform(rawT)).clamp(0.0, 1.0);
                  activeDx = _coverIncomingStartDx * (1.0 - eased);
                  activeOpacity = waitingShuffleConfirm
                      ? 0.0
                      : Curves.easeOut.transform((rawT / 0.55).clamp(0.0, 1.0));
                } else if (liveDraggingCover) {
                  activeDx = _dragVisualDx;
                  activeOpacity =
                      (1.0 - (_dragVisualDx.abs() / travel) * 0.18).clamp(0.82, 1.0);
                }

                final double peekDx = liveDragDir * travel + _dragVisualDx;
                final double peekOpacity =
                    (_dragVisualDx.abs() / (travel * 0.65)).clamp(0.0, 1.0);

                // INVARIANT Stack tree: active vinyl disc NEVER unmounts or remounts
                // across idle <-> dragging <-> sliding states (ZERO playback hitch!).
                return Stack(
                  fit: StackFit.expand,
                  children: [
                    if (_coverSliding && _outgoingTrackId != null)
                      IgnorePointer(
                        key: ValueKey<String>('cover_outgoing_${_outgoingTrackId}_$_coverSlideDir'),
                        child: Opacity(
                          opacity: outOpacity,
                          child: Transform.translate(
                            offset: Offset(outDx, 0),
                            child: RepaintBoundary(
                              child: Center(
                                child: WindChimeVinylDisc(
                                  coverPath: _outgoingCoverPath,
                                  size: widget.coverSize,
                                  isPlaying: false,
                                  trackKey: _outgoingTrackId,
                                  restingRadiusFraction: 0.05,
                                  initialAngleDeg: _outgoingCoverAngleDeg,
                                  initialCircular: _outgoingWasPlaying,
                                  holdShapeOnPause: true,
                                  snapOnTrackChange: false,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),

                    if (liveDraggingCover && liveDragPeek != null)
                      IgnorePointer(
                        key: ValueKey<String>('cover_drag_peek_${liveDragPeek.trackId}'),
                        child: Opacity(
                          opacity: peekOpacity,
                          child: Transform.translate(
                            offset: Offset(peekDx, 0),
                            child: RepaintBoundary(
                              child: Center(
                                child: WindChimeVinylDisc(
                                  coverPath: liveDragPeek.coverPath,
                                  size: widget.coverSize,
                                  isPlaying: false,
                                  trackKey: liveDragPeek.trackId,
                                  restingRadiusFraction: 0.05,
                                  initialCircular: widget.isPlaying,
                                  holdShapeOnPause: true,
                                  snapOnTrackChange: false,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),

                    Opacity(
                      key: const ValueKey<String>('player_active_vinyl_slot'),
                      opacity: activeOpacity,
                      child: Transform.translate(
                        offset: Offset(activeDx, 0),
                        child: activeDiscChild,
                      ),
                    ),
                  ],
                );
              },
              child: RepaintBoundary(
                child: Center(
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: widget.tapCoverToggleLyrics
                        ? () => _triggerVerticalTapToggle(true)
                        : null,
                    child: WindChimeVinylDisc(
                      coverPath: effectiveActiveCoverPath,
                      size: widget.coverSize,
                      isPlaying: widget.isPlaying && !_currentShowLyrics,
                      trackKey: effectiveActiveTrackId,
                      restingRadiusFraction: 0.05,
                      snapOnTrackChange: false,
                      angleSpy: _activeVinylAngleSpy,
                    ),
                  ),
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
    required double lyricsAnimSpeed,
    required int lyricsLineStaggerMs,
    required WindChimeGlassTheme glass,
    required WindChimeL10n l10n,
  }) {
    // Only the lyrics viewport tracks horizontal drag; top-left & top-right buttons stay FIXED!
    final double lyricsDragDx =
        (!_transitioning && _currentShowLyrics) ? _dragVisualDx : 0.0;
    final bool useVertical = _transitioning && _verticalTapTransition;
    double verticalDy = 0.0;
    double verticalOpacity = 1.0;
    if (useVertical) {
      if (isIncoming) {
        final localT = ((progress - 0.06) / 0.94).clamp(0.0, 1.0);
        final eased = _kFluidDecelCurve.transform(localT);
        final fadeT = ((progress - 0.06) / 0.34).clamp(0.0, 1.0);
        verticalDy = widget.height * 0.48 * (1.0 - eased);
        verticalOpacity = Curves.easeOut.transform(fadeT).clamp(0.0, 1.0);
      } else {
        final localT = (progress / 0.48).clamp(0.0, 1.0);
        final eased = Curves.easeOutCubic.transform(localT);
        verticalDy = widget.height * 0.48 * eased;
        verticalOpacity = (1.0 - eased).clamp(0.0, 1.0);
      }
    }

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
        opacity: verticalOpacity,
        child: Transform.translate(
          offset: Offset(0, verticalDy),
          child: Column(
            children: [
              // Fixed top toolbar (NEVER shifts horizontally when swiping tracks in Lyrics mode!)
              GestureDetector(
                behavior: HitTestBehavior.translucent,
                onVerticalDragStart: _onVerticalDragStart,
                onVerticalDragUpdate: _onVerticalDragUpdate,
                onVerticalDragEnd: _onVerticalDragEnd,
                child: Opacity(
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
              ),
              const SizedBox(height: 6),

              // Isolated 5Hz Synchronized Lyrics Viewport (1:1 horizontal follow + staggered switch)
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
                          lyricsAnimSpeed: lyricsAnimSpeed,
                          lyricsLineStaggerMs: lyricsLineStaggerMs,
                          glass: glass,
                          l10n: l10n,
                          viewportWidth: widget.contentWidth,
                          lyricsDragDx: lyricsDragDx,
                          optimisticSwipeSeq: _optimisticLyricsSwipeSeq,
                          optimisticSwipeDir: _optimisticLyricsSwipeDir,
                          optimisticSwipeStartDx: _optimisticLyricsSwipeStartDx,
                          transitioning: _transitioning && !useVertical,
                          transitionProgress: progress,
                          transitionDirection: _direction,
                          isEntering: isIncoming,
                          exitStartDragDx: isIncoming ? 0.0 : _exitStartDragDx,
                          onRequestReturnToCover: () =>
                              _triggerVerticalTapToggle(false),
                        ),
                      ),
                    ),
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

/// Frozen snapshot of the outgoing track's exact lyrics & scroll offset so horizontal
/// Next/Prev track-switch transitions start pixel-identical with zero snap or scrambling.
class _OutgoingLyricsSnapshot {
  const _OutgoingLyricsSnapshot({
    required this.lyrics,
    required this.activeIndex,
    required this.scrollOffset,
    required this.seq,
    required this.startDragDx,
  });

  final TrackLyricsDto? lyrics;
  final int activeIndex;
  final double scrollOffset;
  final int seq;
  final double startDragDx;
}

/// Isolated 5Hz consumer for scrolling synchronized lyrics:
///
/// - 1:1 horizontal finger-following drag + directional staggered Next/Prev track switch
///   (while top-left & top-right toolbar buttons stay completely fixed).
/// - GPU-cached `RepaintBoundary` font-size zoom pivoted on the active lyric line so
///   rapid `A-`/`A+` taps scale silkily with ZERO flicker or 1-frame scroll-jump!
/// - Displays "...静听松风寒..." cleanly when a track has no embedded or `.lrc` lyrics.
class _PlayerLyricsScrollViewport extends ConsumerStatefulWidget {
  const _PlayerLyricsScrollViewport({
    required this.trackId,
    required this.lyrics,
    required this.lyricsLoading,
    required this.trackSwitchDirection,
    required this.fontSize,
    required this.lyricsAnimSpeed,
    required this.lyricsLineStaggerMs,
    required this.glass,
    required this.l10n,
    required this.viewportWidth,
    required this.lyricsDragDx,
    required this.optimisticSwipeSeq,
    required this.optimisticSwipeDir,
    required this.optimisticSwipeStartDx,
    required this.transitioning,
    required this.transitionProgress,
    required this.transitionDirection,
    required this.isEntering,
    required this.exitStartDragDx,
    this.onRequestReturnToCover,
  });

  final int? trackId;
  final TrackLyricsDto? lyrics;
  final bool lyricsLoading;
  final int trackSwitchDirection;
  final double fontSize;
  final double lyricsAnimSpeed;
  final int lyricsLineStaggerMs;
  final WindChimeGlassTheme glass;
  final WindChimeL10n l10n;
  final double viewportWidth;
  final double lyricsDragDx;
  final int optimisticSwipeSeq;
  final int optimisticSwipeDir;
  final double optimisticSwipeStartDx;
  final bool transitioning;
  final double transitionProgress;
  final int transitionDirection;
  final bool isEntering;
  final double exitStartDragDx;
  final VoidCallback? onRequestReturnToCover;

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

  late final AnimationController _trackSwitchCtrl;
  late final AnimationController _fontZoomCtrl;
  late final AnimationController _activeRowCtrl;

  // Deferred font-size commit prevents reflow + 1-frame scroll-jump flicker during zoom!
  late double _committedFontSize;
  double _zoomStartScale = 1.0;
  double _zoomTargetScale = 1.0;
  double _zoomPivotAlignY = -0.12;
  double _lastViewportH = 360.0;
  double _lastPadV = 120.0;

  // Shared active-row animation replaces 200 per-row implicit controllers (120fps!)
  int _curActiveIndex = -1;
  int _prevActiveIndex = -1;

  // Top-pull overscroll-to-cover gesture with mid-scroll bounce anti-mistouch guard
  bool _dragStartedAtTop = false;
  double _topPullOverscroll = 0.0;
  bool _topPullHapticFired = false;
  bool _topPullDismissed = false;
  double _emptyPullDy = 0.0;

  _OutgoingLyricsSnapshot? _exitingSnapshot;
  ScrollController? _outgoingScrollCtrl;
  int _snapshotSeq = 0;
  int _switchDirection = 1;
  bool _trackSwitching = false;
  bool _waitingForSwipedTrack = false;
  Timer? _swipeFallbackTimer;

  int _lastScrolledIndex = -2;
  int? _lastResolvedTrackId;
  bool _userScrolling = false;
  Timer? _resumeAutoScrollTimer;

  int get _effectiveSwitchDurationMs =>
      (520.0 / widget.lyricsAnimSpeed.clamp(0.5, 2.0)).round().clamp(220, 1100);

  double get _effectiveStaggerStep =>
      (widget.lyricsLineStaggerMs / math.max(_effectiveSwitchDurationMs, 1))
          .clamp(0.0, 0.11);

  @override
  void initState() {
    super.initState();
    _committedFontSize = widget.fontSize;
    _lastResolvedTrackId = widget.lyrics?.trackId ?? widget.trackId;
    _trackSwitchCtrl = AnimationController(
      vsync: this,
      duration: Duration(milliseconds: _effectiveSwitchDurationMs),
    )..addStatusListener((status) {
        if (status == AnimationStatus.completed && mounted) {
          if (_waitingForSwipedTrack) return;
          _disposeOutgoingController();
          setState(() {
            _trackSwitching = false;
            _exitingSnapshot = null;
          });
        }
      });
    _trackSwitchCtrl.value = 1.0;

    _fontZoomCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 170),
    )..addStatusListener((status) {
        if (status == AnimationStatus.completed && mounted) {
          _commitPendingFontSize();
        }
      });
    _fontZoomCtrl.value = 1.0;

    _activeRowCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 220),
    )..value = 1.0;

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _scrollToActiveLine(animate: false);
    });
  }

  void _disposeOutgoingController() {
    _outgoingScrollCtrl?.dispose();
    _outgoingScrollCtrl = null;
  }

  double _measureActiveLinePivotAlignY() {
    final targetIdx = _lastScrolledIndex >= 0 ? _lastScrolledIndex : 0;
    final itemCtx = _lineKeys[targetIdx]?.currentContext;
    final viewportCtx = _viewportKey.currentContext;
    if (itemCtx == null || viewportCtx == null) return -0.12;
    final itemBox = itemCtx.findRenderObject() as RenderBox?;
    final viewportBox = viewportCtx.findRenderObject() as RenderBox?;
    if (itemBox == null ||
        viewportBox == null ||
        !itemBox.hasSize ||
        !viewportBox.hasSize ||
        viewportBox.size.height <= 1.0) {
      return -0.12;
    }
    final centerY =
        itemBox.localToGlobal(Offset.zero, ancestor: viewportBox).dy +
        itemBox.size.height * 0.5;
    return ((centerY / viewportBox.size.height) * 2.0 - 1.0).clamp(-0.65, 0.65);
  }

  void _commitPendingFontSize() {
    if ((_committedFontSize - widget.fontSize).abs() <= 0.05) {
      if (_zoomStartScale != 1.0 || _zoomTargetScale != 1.0) {
        setState(() {
          _zoomStartScale = 1.0;
          _zoomTargetScale = 1.0;
        });
      }
      return;
    }

    final oldSize = _committedFontSize;
    final newSize = widget.fontSize;
    final ratio = newSize / oldSize;

    // Exact padV-aware pre-commit pixel anchor so committing `_committedFontSize`
    // matches the visual zoom endpoint with zero jump!
    if (_scrollController.hasClients) {
      final pos = _scrollController.position;
      final desiredCenterY = _lastViewportH * 0.44;
      final contentY = pos.pixels + desiredCenterY - _lastPadV;
      if (contentY > 1.0) {
        final estimated = (_lastPadV + contentY * ratio - desiredCenterY).clamp(
          pos.minScrollExtent,
          pos.maxScrollExtent,
        );
        pos.correctPixels(estimated);
      }
    }

    setState(() {
      _committedFontSize = newSize;
      _zoomStartScale = 1.0;
      _zoomTargetScale = 1.0;
    });

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && !_userScrolling) {
        _scrollToActiveLine(animate: false, force: true);
      }
    });
  }

  void _startHorizontalTrackSwitch({
    required TrackLyricsDto? outgoingLyrics,
    required int direction,
    required double startDragDx,
    required bool waitingForNewTrack,
  }) {
    final oldOffset = _scrollController.hasClients
        ? _scrollController.offset
        : 0.0;
    _disposeOutgoingController();
    _outgoingScrollCtrl = ScrollController(initialScrollOffset: oldOffset);
    _exitingSnapshot = _OutgoingLyricsSnapshot(
      lyrics: outgoingLyrics,
      activeIndex: _lastScrolledIndex,
      scrollOffset: oldOffset,
      seq: ++_snapshotSeq,
      startDragDx: startDragDx,
    );
    _switchDirection = direction < 0 ? -1 : 1;
    _waitingForSwipedTrack = waitingForNewTrack;
    _trackSwitching = true;
    _trackSwitchCtrl
      ..duration = Duration(milliseconds: _effectiveSwitchDurationMs)
      ..forward(from: 0.0);
  }

  @override
  void didUpdateWidget(covariant _PlayerLyricsScrollViewport oldWidget) {
    super.didUpdateWidget(oldWidget);
    final oldLyrics = oldWidget.lyrics;
    final newLyrics = widget.lyrics;
    final nextResolvedId = newLyrics?.trackId ?? widget.trackId;

    // 0. Optimistic horizontal finger swipe just released -> start gliding old lyrics out
    //    immediately from exact release pixel offset (ZERO backward rebound!)
    if (widget.optimisticSwipeSeq != oldWidget.optimisticSwipeSeq) {
      _swipeFallbackTimer?.cancel();
      _startHorizontalTrackSwitch(
        outgoingLyrics: oldLyrics,
        direction: widget.optimisticSwipeDir,
        startDragDx: widget.optimisticSwipeStartDx,
        waitingForNewTrack: true,
      );
      _swipeFallbackTimer = Timer(const Duration(milliseconds: 520), () {
        if (!mounted || !_waitingForSwipedTrack) return;
        _disposeOutgoingController();
        setState(() {
          _waitingForSwipedTrack = false;
          _trackSwitching = false;
          _exitingSnapshot = null;
        });
      });
      return;
    }

    // 1. New track's lyrics (or empty placeholder) resolved:
    if (!widget.lyricsLoading &&
        nextResolvedId != null &&
        _lastResolvedTrackId != null &&
        nextResolvedId != _lastResolvedTrackId) {
      _swipeFallbackTimer?.cancel();
      if (_waitingForSwipedTrack) {
        // Outgoing lyrics already departed along finger trajectory; seamlessly run
        // incoming horizontal tier-by-tier cascade without restarting outgoing!
        _waitingForSwipedTrack = false;
        if (_trackSwitchCtrl.value > 0.45) {
          _trackSwitchCtrl.forward(from: 0.08);
        } else if (!_trackSwitchCtrl.isAnimating) {
          _trackSwitchCtrl.forward(from: 0.0);
        }
      } else {
        _startHorizontalTrackSwitch(
          outgoingLyrics: oldLyrics,
          direction: widget.trackSwitchDirection,
          startDragDx: 0.0,
          waitingForNewTrack: false,
        );
      }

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

    // 2. Same track but lyrics source/list changed (Embedded <-> LRC priority switch)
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

    // 3. Re-entering Lyrics from Cover -> snap scroll to active line before entry
    if (!oldWidget.isEntering && widget.isEntering && widget.transitioning) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _scrollToActiveLine(animate: false);
      });
      return;
    }

    // 4. Font size changed (`A-` / `A+`) -> smooth GPU-cached zoom centered on active line,
    //    committing reflow ONLY after zoom settles (ZERO flicker, ZERO rapid-tap stutter!)
    if ((oldWidget.fontSize - widget.fontSize).abs() > 0.05) {
      final liveT = Curves.easeOutCubic.transform(_fontZoomCtrl.value);
      final liveScale =
          lerpDouble(_zoomStartScale, _zoomTargetScale, liveT) ?? 1.0;
      _zoomStartScale = liveScale;
      _zoomTargetScale = (widget.fontSize / _committedFontSize).clamp(0.42, 2.4);
      _zoomPivotAlignY = _measureActiveLinePivotAlignY();
      _fontZoomCtrl.forward(from: 0.0);
    }
  }

  @override
  void dispose() {
    _swipeFallbackTimer?.cancel();
    _resumeAutoScrollTimer?.cancel();
    _disposeOutgoingController();
    _trackSwitchCtrl.dispose();
    _fontZoomCtrl.dispose();
    _activeRowCtrl.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  bool _handleScrollNotification(ScrollNotification notification) {
    if (notification is UserScrollNotification) {
      if (notification.direction != ScrollDirection.idle) {
        _pauseAutoScrollTemporarily();
      }
      return false;
    }
    if (notification is ScrollStartNotification) {
      _topPullOverscroll = 0.0;
      _topPullHapticFired = false;
      _topPullDismissed = false;
      // Only allow top-pull return to Cover when the gesture STARTS already at the top!
      // If the user scrolled from mid-lyrics to the top, bounce back first to prevent mistouch.
      _dragStartedAtTop =
          notification.dragDetails != null && notification.metrics.pixels <= 2.0;
      return false;
    }
    if (notification is ScrollUpdateNotification) {
      if (notification.dragDetails != null) {
        if (_dragStartedAtTop && notification.metrics.pixels < 0.0) {
          final pull = -notification.metrics.pixels;
          if (pull > _topPullOverscroll) {
            _topPullOverscroll = pull;
          }
          if (_topPullOverscroll >= 62.0 && !_topPullHapticFired) {
            _topPullHapticFired = true;
            WindChimeHaptics.tick();
          }
        } else if (notification.metrics.pixels > 12.0) {
          _dragStartedAtTop = false;
          _topPullOverscroll = 0.0;
        }
      } else if (_dragStartedAtTop &&
          _topPullOverscroll >= 62.0 &&
          !_topPullDismissed) {
        // Finger just released past top overscroll threshold -> glide cleanly back to Cover!
        _topPullDismissed = true;
        _dragStartedAtTop = false;
        _topPullOverscroll = 0.0;
        widget.onRequestReturnToCover?.call();
      }
      return false;
    }
    if (notification is ScrollEndNotification) {
      if (_dragStartedAtTop &&
          _topPullOverscroll >= 62.0 &&
          !_topPullDismissed) {
        _topPullDismissed = true;
        widget.onRequestReturnToCover?.call();
      }
      _dragStartedAtTop = false;
      _topPullOverscroll = 0.0;
      return false;
    }
    return false;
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

    if (activeIndex != _curActiveIndex) {
      _prevActiveIndex = _curActiveIndex;
      _curActiveIndex = activeIndex;
      if (!_trackSwitching) {
        _activeRowCtrl.forward(from: 0.0);
      } else {
        _activeRowCtrl.value = 1.0;
      }
    }

    if (isSynced && lines.isNotEmpty && !_userScrolling) {
      final target = activeIndex < 0 ? 0 : activeIndex;
      if (target != _lastScrolledIndex) {
        final shouldAnimate = _lastScrolledIndex >= 0 && !_trackSwitching;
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
    final double dragDx = !_trackSwitching ? widget.lyricsDragDx : 0.0;
    final double dragOpacity = dragDx.abs() > 0.5
        ? (1.0 - (dragDx.abs() / math.max(widget.viewportWidth, 1.0)) * 0.35)
            .clamp(0.55, 1.0)
        : 1.0;
    final double staggerStep = _effectiveStaggerStep;

    return LayoutBuilder(
      builder: (context, constraints) {
        final viewportH = constraints.maxHeight;
        final padV = (viewportH * 0.38).clamp(48.0, 160.0);
        if (viewportH > 1.0) {
          _lastViewportH = viewportH;
          _lastPadV = padV;
        }
        final staggerBasePx = (widget.viewportWidth * 0.38).clamp(92.0, 186.0);

        return ClipRect(
          child: WindChimeFeatherMask(
            preset: WindChimeFeatherPreset.vertical25,
            child: AnimatedBuilder(
              animation: _trackSwitchCtrl,
              builder: (context, _) {
                final switchProgress = _trackSwitching
                    ? _trackSwitchCtrl.value
                    : 1.0;
                final bool hideIncomingUntilLoaded =
                    _trackSwitching && _waitingForSwipedTrack;

                return Stack(
                  fit: StackFit.expand,
                  children: [
                    // Outgoing previous-track lyrics cascading smoothly out horizontally
                    if (_trackSwitching && _exitingSnapshot != null)
                      _buildOutgoingPlane(
                        snapshot: _exitingSnapshot!,
                        padV: padV,
                        switchProgress: switchProgress,
                        staggerBasePx: staggerBasePx,
                        staggerStep: staggerStep,
                      ),

                    // Active incoming/steady lyrics plane (100% INVARIANT Transform.scale -> ZERO unmount/frame-drop!)
                    Opacity(
                      key: const ValueKey<String>('lyrics_active_plane'),
                      opacity: hideIncomingUntilLoaded ? 0.0 : dragOpacity,
                      child: Transform.translate(
                        offset: Offset(dragDx, 0),
                        child: AnimatedBuilder(
                          animation: _fontZoomCtrl,
                          builder: (context, child) {
                            final zoomT = Curves.easeOutCubic.transform(
                              _fontZoomCtrl.value,
                            );
                            final scale =
                                lerpDouble(
                                  _zoomStartScale,
                                  _zoomTargetScale,
                                  zoomT,
                                ) ??
                                1.0;
                            return Transform.scale(
                              scale: scale,
                              alignment: Alignment(0, _zoomPivotAlignY),
                              child: child,
                            );
                          },
                          child: RepaintBoundary(
                            child: SizedBox.expand(
                              key: _viewportKey,
                              child: lines.isEmpty
                                  ? _buildEmptyPlaceholder(
                                      glass: widget.glass,
                                      l10n: widget.l10n,
                                      fontSize: _committedFontSize,
                                      useHorizontalStagger:
                                          widget.transitioning ||
                                          (_trackSwitching &&
                                              !hideIncomingUntilLoaded),
                                      staggerProgress: _trackSwitching
                                          ? switchProgress
                                          : widget.transitionProgress,
                                      staggerDirection: _trackSwitching
                                          ? _switchDirection
                                          : widget.transitionDirection,
                                      isEntering: _trackSwitching
                                          ? true
                                          : widget.isEntering,
                                      baseTravelPx: _trackSwitching
                                          ? staggerBasePx
                                          : 74.0,
                                      startDragDx: _trackSwitching
                                          ? 0.0
                                          : widget.exitStartDragDx,
                                      staggerStep: staggerStep,
                                    )
                                  : NotificationListener<ScrollNotification>(
                                      onNotification: _handleScrollNotification,
                                      child: SingleChildScrollView(
                                        controller: _scrollController,
                                        physics: const BouncingScrollPhysics(
                                          parent:
                                              AlwaysScrollableScrollPhysics(),
                                        ),
                                        padding: EdgeInsets.symmetric(
                                          vertical: padV,
                                          horizontal: 8,
                                        ),
                                        child: AnimatedBuilder(
                                          animation: _activeRowCtrl,
                                          builder: (context, _) {
                                            final activeRowT =
                                                Curves.easeOutCubic.transform(
                                                  _activeRowCtrl.value,
                                                );
                                            return Column(
                                              crossAxisAlignment:
                                                  CrossAxisAlignment.center,
                                              children: [
                                                if (!isSynced)
                                                  Padding(
                                                    padding:
                                                        const EdgeInsets.only(
                                                          bottom: 12,
                                                        ),
                                                    child: Text(
                                                      widget
                                                          .l10n
                                                          .lyricsUnsyncedHint,
                                                      style: TextStyle(
                                                        fontSize: 11.5,
                                                        fontWeight:
                                                            FontWeight.w600,
                                                        color: widget
                                                            .glass
                                                            .foregroundMutedColor,
                                                      ),
                                                    ),
                                                  ),
                                                for (
                                                  int i = 0;
                                                  i < lines.length;
                                                  i++
                                                )
                                                  _buildLyricRow(
                                                    index: i,
                                                    line: lines[i],
                                                    isSynced: isSynced,
                                                    isActive:
                                                        isSynced &&
                                                        i == activeIndex,
                                                    activeWeight: !isSynced
                                                        ? 0.0
                                                        : (i == _curActiveIndex
                                                              ? activeRowT
                                                              : (i == _prevActiveIndex
                                                                    ? (1.0 -
                                                                          activeRowT)
                                                                    : 0.0)),
                                                    visualRank:
                                                        (i - windowStart + 1)
                                                            .clamp(1, 7),
                                                    trackSwitching:
                                                        _trackSwitching &&
                                                        !hideIncomingUntilLoaded,
                                                    switchProgress:
                                                        switchProgress,
                                                    staggerBasePx:
                                                        staggerBasePx,
                                                    staggerStep: staggerStep,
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
    required double switchProgress,
    required double staggerBasePx,
    required double staggerStep,
  }) {
    final oldLines = snapshot.lyrics?.lines ?? const [];
    final oldSynced = snapshot.lyrics?.isSynced ?? false;
    final int anchor = snapshot.activeIndex >= 0 ? snapshot.activeIndex : 0;
    final int winStart = math.max(0, anchor - 2);

    return IgnorePointer(
      key: ValueKey<String>('lyrics_outgoing_plane_${snapshot.seq}'),
      child: RepaintBoundary(
        child: oldLines.isEmpty
            ? _buildEmptyPlaceholder(
                glass: widget.glass,
                l10n: widget.l10n,
                fontSize: _committedFontSize,
                useHorizontalStagger: true,
                staggerProgress: switchProgress,
                staggerDirection: _switchDirection,
                isEntering: false,
                baseTravelPx: staggerBasePx,
                startDragDx: snapshot.startDragDx,
                staggerStep: staggerStep,
              )
            : SingleChildScrollView(
                controller: _outgoingScrollCtrl,
                physics: const NeverScrollableScrollPhysics(),
                padding: EdgeInsets.symmetric(vertical: padV, horizontal: 8),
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
                      _buildOutgoingRowText(
                        line: oldLines[i],
                        isSynced: oldSynced,
                        isActive: oldSynced && i == snapshot.activeIndex,
                        visualRank: (i - winStart + 1).clamp(1, 7),
                        switchProgress: switchProgress,
                        staggerBasePx: staggerBasePx,
                        staggerStep: staggerStep,
                        startDragDx: snapshot.startDragDx,
                      ),
                  ],
                ),
              ),
      ),
    );
  }

  Widget _buildOutgoingRowText({
    required LyricLineDto line,
    required bool isSynced,
    required bool isActive,
    required int visualRank,
    required double switchProgress,
    required double staggerBasePx,
    required double staggerStep,
    required double startDragDx,
  }) {
    final hTransform = computeDirectionalStaggerTransform(
      progress: switchProgress,
      tierIndex: visualRank,
      direction: _switchDirection,
      isEntering: false,
      baseTravelPx: staggerBasePx,
      startDragDx: startDragDx,
      staggerStep: staggerStep,
    );

    return Opacity(
      opacity: hTransform.opacity,
      child: Transform.translate(
        offset: Offset(hTransform.dx, 0),
        child: _buildStaticRowText(
          line: line,
          isSynced: isSynced,
          isActive: isActive,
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
    required double staggerProgress,
    required int staggerDirection,
    required bool isEntering,
    required double baseTravelPx,
    required double startDragDx,
    required double staggerStep,
  }) {
    final hTransform = useHorizontalStagger
        ? computeDirectionalStaggerTransform(
            progress: staggerProgress,
            tierIndex: 2,
            direction: staggerDirection,
            isEntering: isEntering,
            baseTravelPx: baseTravelPx,
            startDragDx: startDragDx,
            staggerStep: staggerStep,
          )
        : (dx: 0.0, opacity: 1.0);

    return Opacity(
      opacity: hTransform.opacity,
      child: Transform.translate(
        offset: Offset(hTransform.dx, 0),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.onRequestReturnToCover,
          onVerticalDragStart: (_) => _emptyPullDy = 0.0,
          onVerticalDragUpdate: (d) => _emptyPullDy += d.delta.dy,
          onVerticalDragEnd: (d) {
            final vel = d.primaryVelocity ?? 0.0;
            final dy = _emptyPullDy;
            _emptyPullDy = 0.0;
            if (dy >= 48.0 || vel >= 220.0) {
              widget.onRequestReturnToCover?.call();
            }
          },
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
                ),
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
    final fontSize = _committedFontSize;
    final Color textColor = !isSynced
        ? glass.foregroundStrongColor.withValues(alpha: 0.90)
        : (isActive
              ? glass.accentColor
              : glass.foregroundColor.withValues(alpha: 0.56));
    final Color transColor = !isSynced
        ? glass.foregroundColor.withValues(alpha: 0.72)
        : (isActive
              ? glass.accentColor.withValues(alpha: 0.88)
              : glass.foregroundMutedColor.withValues(alpha: 0.52));

    return Container(
      width: double.infinity,
      padding: EdgeInsets.symmetric(
        vertical: fontSize * 0.42,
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
              ),
            ),
            if (line.translation != null && line.translation!.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 3),
                child: Text(
                  line.translation!,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: (fontSize * 0.78).clamp(8.0, 26.0),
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
    required double activeWeight,
    required int visualRank,
    required bool trackSwitching,
    required double switchProgress,
    required double staggerBasePx,
    required double staggerStep,
  }) {
    final glass = widget.glass;
    final fontSize = _committedFontSize;

    final Color inactiveTextColor = glass.foregroundColor.withValues(
      alpha: 0.56,
    );
    final Color inactiveTransColor = glass.foregroundMutedColor.withValues(
      alpha: 0.52,
    );
    final Color resolvedColor = !isSynced
        ? glass.foregroundStrongColor.withValues(alpha: 0.90)
        : (Color.lerp(inactiveTextColor, glass.accentColor, activeWeight) ??
              inactiveTextColor);
    final Color transColor = !isSynced
        ? glass.foregroundColor.withValues(alpha: 0.72)
        : (Color.lerp(
                inactiveTransColor,
                glass.accentColor.withValues(alpha: 0.88),
                activeWeight,
              ) ??
              inactiveTransColor);
    final double rowScale = 1.0 + 0.04 * activeWeight;

    final ({double dx, double opacity}) hTransform;
    if (trackSwitching) {
      hTransform = computeDirectionalStaggerTransform(
        progress: switchProgress,
        tierIndex: visualRank,
        direction: _switchDirection,
        isEntering: true,
        baseTravelPx: staggerBasePx,
        startDragDx: 0.0,
        staggerStep: staggerStep,
      );
    } else if (widget.transitioning) {
      hTransform = computeDirectionalStaggerTransform(
        progress: widget.transitionProgress,
        tierIndex: visualRank,
        direction: widget.transitionDirection,
        isEntering: widget.isEntering,
        baseTravelPx: 74.0,
        startDragDx: widget.exitStartDragDx,
        staggerStep: staggerStep,
      );
    } else {
      hTransform = (dx: 0.0, opacity: 1.0);
    }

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
                vertical: fontSize * 0.42,
                horizontal: 6,
              ),
              child: Transform.scale(
                scale: rowScale,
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
                        fontWeight: isActive
                            ? FontWeight.w700
                            : FontWeight.w500,
                        color: resolvedColor,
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
                            fontSize: (fontSize * 0.78).clamp(8.0, 26.0),
                            height: 1.32,
                            fontWeight: isActive
                                ? FontWeight.w600
                                : FontWeight.w400,
                            color: transColor,
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
