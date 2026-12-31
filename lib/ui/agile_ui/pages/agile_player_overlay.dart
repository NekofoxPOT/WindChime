import 'dart:async';
import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/physics.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:windchime/core/l10n/windchime_l10n.dart';
import 'package:windchime/core/platform/platform_bridge.dart';
import 'package:windchime/core/platform/windchime_haptics.dart';
import 'package:windchime/core/state/navigation_state.dart';
import 'package:windchime/core/state/windchime_state.dart';
import 'package:windchime/src/rust/api/commands/playback.dart' as rust_pb;
import 'package:windchime/src/rust/api/dto.dart';
import 'package:windchime/ui/agile_ui/agile_ui_theme.dart';
import 'package:windchime/ui/agile_ui/widgets/agile_mini_disc_capsule.dart';
import 'package:windchime/core/utils/lyrics_sync.dart';
import 'package:windchime/core/utils/windchime_formatters.dart';
import 'package:windchime/ui/shared/racing_chevrons.dart';

/// Fullscreen Player Overlay for `agile_ui` (灵动):
///
/// - Expands/collapses as a smooth rounded-rect mask over the stationary shell;
///   only the circular cover and Play/Pause icon translate & scale while all other
///   controls stay locked in their exact relative positions and fade cleanly.
/// - Shares continuous vinyl rotation angle and ambient glow phase with the shell
///   so opening/closing never resets either angle or glare position.
/// - **Default Mode**: circular spinning vinyl cover, horizontal swipe skip, and
///   damped pull-down morph into **Apple Music Big-Font Lyrics Mode** with
///   top-to-bottom cascading lyrics reveal.
/// - **Apple Music Lyrics Mode**: shared-size bottom expanded capsule (`AgileDockMetrics`),
///   direct right-edge vertical drag for volume, two-finger pinch to zoom lyric font size,
///   and silky continuous focus/blur transitions without 5Hz rebuilds or reflow jumps.
/// Helper deriving 720px cached medium cover path from a 128px thumb path.
String? _deriveAgileMediumCover(String? thumbPath) {
  if (thumbPath == null || thumbPath.isEmpty) return null;
  if (thumbPath.contains('/thumb/')) {
    return thumbPath.replaceFirst('/thumb/', '/medium/');
  }
  if (thumbPath.contains('\\thumb\\')) {
    return thumbPath.replaceFirst('\\thumb\\', '\\medium\\');
  }
  return thumbPath;
}

class AgilePlayerOverlay extends ConsumerStatefulWidget {
  const AgilePlayerOverlay({
    super.key,
    required this.animation,
    this.isOpen = true,
    this.isSettled = true,
    this.openedFromExpanded = false,
    required this.sourceCoverRect,
    this.sourceCapsuleRect,
    this.vinylAngle,
    this.ambientPhase,
    required this.discOnRight,
    required this.onClose,
    required this.onOpenQueue,
  });

  final Animation<double> animation;
  final bool isOpen;
  final bool isSettled;
  final bool openedFromExpanded;
  final Rect? sourceCoverRect;
  final Rect? sourceCapsuleRect;
  final ValueListenable<double>? vinylAngle;
  final ValueListenable<double>? ambientPhase;
  final bool discOnRight;
  final VoidCallback onClose;
  final VoidCallback onOpenQueue;

  @override
  ConsumerState<AgilePlayerOverlay> createState() => _AgilePlayerOverlayState();
}

enum _CoverDragAxis { none, horizontalSkip, pullDownLyrics }

class _AgileDynamicMaskClipper extends CustomClipper<RRect> {
  const _AgileDynamicMaskClipper({required this.rect, required this.radius});

  final Rect rect;
  final double radius;

  @override
  RRect getClip(Size size) =>
      RRect.fromRectAndRadius(rect, Radius.circular(radius));

  @override
  bool shouldReclip(covariant _AgileDynamicMaskClipper oldClipper) =>
      oldClipper.rect != rect || oldClipper.radius != radius;
}

class _AgilePlayerOverlayState extends ConsumerState<AgilePlayerOverlay>
    with TickerProviderStateMixin {
  final ValueNotifier<double> _fallbackVinylAngle = ValueNotifier<double>(0.0);
  final ValueNotifier<double> _fallbackAmbientPhase = ValueNotifier<double>(
    0.0,
  );

  ValueListenable<double> get _effectiveVinylAngle =>
      widget.vinylAngle ?? _fallbackVinylAngle;
  ValueListenable<double> get _effectiveAmbientPhase =>
      widget.ambientPhase ?? _fallbackAmbientPhase;

  late final AnimationController _lyricsModeCtrl;
  late final AnimationController _lyricsRingRevealCtrl;
  late final AnimationController _openRingRetractCtrl;
  late final AnimationController _lyricsCapVertCtrl;
  late final AnimationController _lyricsCapPressScaleCtrl;
  late final AnimationController _coverDragResetCtrl;
  late final AnimationController _coverSlideCtrl;

  // Cover 2-axis gesture & 1:1 adjacent-disc relay state
  _CoverDragAxis _coverAxis = _CoverDragAxis.none;
  double _coverDragAccumX = 0.0;
  double _coverDragAccumY = 0.0;
  double _coverDragDx = 0.0;
  double _coverDragResetStartDx = 0.0;
  bool _coverPullTickFired = false;
  bool _drivingLyricsFromSelf = false;
  bool _lyricsReversing = false;
  double _lyricsEnterPeakT = 0.0;
  double _lyricsExitMinT = 1.0;
  int _lyricsAnimSeq = 0;
  int _horizontalSlideDir = 1;
  double _lastStageWidth = 412.0;
  double _lastLyricsVerticalTravel = 400.0;
  double _openMaskPeakT = 0.0;

  // Continuous horizontal cover relay (zero snap-back on swipe release!)
  String? _outgoingCoverPath;
  int? _outgoingTrackId;
  String? _incomingPeekCoverPath;
  int? _incomingPeekTrackId;
  double _coverSlideExitStartDx = 0.0;
  double _coverSlideIncomingStartDx = 0.0;
  int _coverSlideDir = 1;
  bool _coverSliding = false;
  bool _pendingSwipeSwitch = false;
  Timer? _pendingSwipeFallbackTimer;
  int? _lastObservedTrackId;
  String? _lastObservedCoverPath;

  // Lyrics Mode bottom capsule gesture state
  int _lyricsCapsuleSlideDir = 1;
  bool _lyricsTitleScrubActive = false;
  int _lyricsCapVertAnimSeq = 0;
  double _lyricsCapDragAccumY = 0.0;
  bool _lyricsCapVertTickFired = false;
  int _lyricsCapPressSeq = 0;
  int? _lyricsCapPressPointer;
  Offset? _lyricsCapPressDownPos;

  // Two-finger pinch-to-zoom lyrics font size state (tracked above siblings)
  final Map<int, Offset> _lyricsPointers = <int, Offset>{};
  bool _lyricsPinching = false;
  double _pinchStartDist = 1.0;
  double _pinchBaseFontSize = 18.0;
  double _pinchPreviewFontSize = 18.0;
  final ValueNotifier<double> _pinchScaleNotifier = ValueNotifier<double>(1.0);
  bool _pinchHudVisible = false;
  int _lastPinchHapticPt = 18;
  Timer? _pinchHudTimer;
  int _pinchCommitSeq = 0;

  // Inline Volume & Lyrics right-edge direct vertical drag volume bar state
  bool _volumeBarOpen = false;
  bool _edgeVolVisible = false;
  bool _edgeVolOnLeft = false;
  bool _edgeVolDragging = false;
  double _edgeVolStartY = 0.0;
  double _edgeVolBaseRatio = 0.5;
  double _edgeVolVisualRatio = 0.5;
  int _lastEdgeHapticVol = -1;
  int _lastSliderHapticVol = -1;
  DateTime _lastLocalVolumeEditAt = DateTime.fromMillisecondsSinceEpoch(0);
  Timer? _edgeVolHideTimer;
  HardwareVolumeSnapshot _vol = const HardwareVolumeSnapshot(
    min: 0,
    current: 8,
    max: 15,
  );
  StreamSubscription<HardwareVolumeSnapshot>? _volSub;

  @override
  void initState() {
    super.initState();
    _openMaskPeakT = widget.isSettled ? 1.0 : 0.0;
    final initialLyrics = ref.read(shellNavigationProvider).playerLyricsVisible;
    _lyricsEnterPeakT = initialLyrics ? 1.0 : 0.0;
    _lyricsExitMinT = initialLyrics ? 1.0 : 0.0;
    _lyricsModeCtrl = AnimationController.unbounded(
      vsync: this,
      value: initialLyrics ? 1.0 : 0.0,
    )..addListener(_syncLyricsRingReveal);
    _lyricsRingRevealCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 220),
      value: initialLyrics && widget.isSettled ? 1.0 : 0.0,
    );
    _openRingRetractCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 170),
      value: widget.isSettled ? 1.0 : 0.0,
    );
    if (widget.isOpen && !widget.isSettled && !initialLyrics) {
      unawaited(_openRingRetractCtrl.forward(from: 0.0));
    }
    _lyricsCapVertCtrl = AnimationController.unbounded(
      vsync: this,
      value: 0.0,
    );
    _lyricsCapPressScaleCtrl = AnimationController.unbounded(
      vsync: this,
      value: 1.0,
    );

    _coverDragResetCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 280),
    )..addListener(() {
        if (!mounted ||
            _coverAxis == _CoverDragAxis.horizontalSkip ||
            _coverSliding) {
          return;
        }
        final t = AgileUiMotion.springOvershoot.transform(
          _coverDragResetCtrl.value,
        );
        setState(() {
          _coverDragDx = _coverDragResetStartDx * (1.0 - t);
        });
      });

    _coverSlideCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 380),
      value: 1.0,
    )..addStatusListener((status) {
        if (status == AnimationStatus.completed && mounted) {
          setState(() {
            _coverSliding = false;
            _outgoingCoverPath = null;
            _outgoingTrackId = null;
            _coverSlideExitStartDx = 0.0;
            _coverSlideIncomingStartDx = 0.0;
            if (!_pendingSwipeSwitch) {
              _incomingPeekCoverPath = null;
              _incomingPeekTrackId = null;
            }
          });
        }
      });

    // Defer platform-channel volume queries past Frame 0 so tapping the Music
    // Circle has zero MethodChannel contention during initial open rasterization!
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      unawaited(_refreshVolume());
      unawaited(
        WindChimePlatformBridge.instance.setHardwareVolumeObservation(true),
      );
      _volSub = WindChimePlatformBridge.instance.hardwareVolumeChanges.listen((
        snap,
      ) {
        if (!mounted) return;
        if (_edgeVolDragging ||
            DateTime.now().difference(_lastLocalVolumeEditAt) <
                const Duration(milliseconds: 350)) {
          return;
        }
        if (snap.current == _vol.current &&
            snap.max == _vol.max &&
            snap.min == _vol.min) {
          return;
        }
        if (snap.current != _vol.current) {
          if (snap.current <= snap.min || snap.current >= snap.max) {
            WindChimeHaptics.impact();
          } else {
            WindChimeHaptics.tick();
          }
        }
        setState(() {
          _vol = snap;
          _edgeVolVisualRatio = _computeVolumeRatio(snap);
        });
      });
    });
  }

  @override
  void didUpdateWidget(covariant AgilePlayerOverlay oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.isOpen != oldWidget.isOpen) {
      _openMaskPeakT = widget.isOpen
          ? widget.animation.value.clamp(0.0, 1.0)
          : 0.0;
      if (widget.isOpen && _lyricsModeCtrl.value < 0.99) {
        unawaited(_openRingRetractCtrl.forward(from: 0.0));
      } else {
        _openRingRetractCtrl.stop();
        _openRingRetractCtrl.value = 1.0;
      }
    }
    if (widget.isOpen != oldWidget.isOpen ||
        widget.isSettled != oldWidget.isSettled) {
      _syncLyricsRingReveal();
      if (!widget.isOpen) {
        _releaseLyricsCapPress(immediate: true);
      }
    }
  }

  @override
  void dispose() {
    _volSub?.cancel();
    unawaited(
      WindChimePlatformBridge.instance.setHardwareVolumeObservation(false),
    );
    _edgeVolHideTimer?.cancel();
    _pinchHudTimer?.cancel();
    _pendingSwipeFallbackTimer?.cancel();
    _coverDragResetCtrl.dispose();
    _coverSlideCtrl.dispose();
    _lyricsModeCtrl.removeListener(_syncLyricsRingReveal);
    _lyricsRingRevealCtrl.dispose();
    _openRingRetractCtrl.dispose();
    _lyricsCapVertCtrl.dispose();
    _lyricsCapPressScaleCtrl.dispose();
    _lyricsModeCtrl.dispose();
    _pinchScaleNotifier.dispose();
    _fallbackVinylAngle.dispose();
    _fallbackAmbientPhase.dispose();
    super.dispose();
  }

  double _computeVolumeRatio(HardwareVolumeSnapshot snap) {
    final minV = snap.min.toDouble();
    final maxV = math.max(snap.max, snap.min + 1).toDouble();
    return ((snap.current.toDouble() - minV) / (maxV - minV)).clamp(0.0, 1.0);
  }

  Future<void> _refreshVolume() async {
    final snap = await WindChimePlatformBridge.instance.getSystemVolume();
    if (mounted) {
      setState(() {
        _vol = snap;
        if (!_edgeVolDragging) {
          _edgeVolVisualRatio = _computeVolumeRatio(snap);
        }
      });
    }
  }

  void _setLyricsProviderState(bool visible) {
    if (ref.read(shellNavigationProvider).playerLyricsVisible == visible) {
      return;
    }
    _drivingLyricsFromSelf = true;
    try {
      ref.read(shellNavigationProvider.notifier).setPlayerLyricsVisible(visible);
    } finally {
      _drivingLyricsFromSelf = false;
    }
  }

  void _syncLyricsRingReveal() {
    if (!mounted) return;
    final settled = widget.isSettled && widget.isOpen;
    final v = _lyricsModeCtrl.value;
    if (!settled || _lyricsReversing || v < 0.94) {
      if (_lyricsRingRevealCtrl.value != 0.0 ||
          _lyricsRingRevealCtrl.isAnimating) {
        _lyricsRingRevealCtrl.stop();
        _lyricsRingRevealCtrl.value = 0.0;
      }
    } else if (!_lyricsModeCtrl.isAnimating && v >= 0.999) {
      // Opened directly into Lyrics Mode: ring stayed continuously wrapped around
      // the hero cover throughout open flight -> instantaneous 1.0 handoff (zero blink).
      _lyricsRingRevealCtrl.stop();
      _lyricsRingRevealCtrl.value = 1.0;
    } else if (v >= 0.95 &&
        !_lyricsRingRevealCtrl.isAnimating &&
        _lyricsRingRevealCtrl.value < 0.999) {
      unawaited(_lyricsRingRevealCtrl.forward(from: 0.0));
    }
  }

  void _animateLyricsTo(double target, {double velocity = 0.0}) {
    final seq = ++_lyricsAnimSeq;
    final sim = SpringSimulation(
      AgileUiMotion.lyricsContinueSpring,
      _lyricsModeCtrl.value,
      target,
      velocity,
      tolerance: AgileUiMotion.lyricsSpringTolerance,
    );
    unawaited(
      _lyricsModeCtrl.animateWith(sim).whenComplete(() {
        if (!mounted ||
            seq != _lyricsAnimSeq ||
            _coverAxis == _CoverDragAxis.pullDownLyrics) {
          return;
        }
        _lyricsModeCtrl.value = target;
      }),
    );
  }

  void _enterLyricsMode() {
    _coverDragResetCtrl.stop();
    setState(() {
      _volumeBarOpen = false;
      _coverDragDx = 0.0;
      _lyricsReversing = false;
      _lyricsEnterPeakT = _lyricsModeCtrl.value.clamp(0.0, 1.0);
    });
    _setLyricsProviderState(true);
    _animateLyricsTo(1.0);
  }

  void _exitLyricsMode() {
    _edgeVolHideTimer?.cancel();
    _pinchHudTimer?.cancel();
    _lyricsPointers.clear();
    setState(() {
      _edgeVolVisible = false;
      _edgeVolDragging = false;
      _lyricsCapDragAccumY = 0.0;
      _lyricsCapVertTickFired = false;
      _lyricsPinching = false;
      _pinchHudVisible = false;
      _lyricsReversing = true;
      _lyricsExitMinT = _lyricsModeCtrl.value.clamp(0.0, 1.0);
    });
    _lyricsCapVertAnimSeq++;
    _lyricsCapVertCtrl.stop();
    _lyricsCapVertCtrl.value = 0.0;
    _releaseLyricsCapPress();
    _pinchScaleNotifier.value = 1.0;
    _syncLyricsRingReveal();
    _setLyricsProviderState(false);
    _animateLyricsTo(0.0);
  }

  // -------------------------------------------------------------------------
  // Default Mode Circular Cover 2-Axis Gestures (1:1 Relay Skip | Damped Pull-Down Lyrics)
  // -------------------------------------------------------------------------

  double get _coverTravelPx => math.max(240.0, _lastStageWidth * 0.92);

  ({int? trackId, String? coverPath}) _resolveAdjacentCover(int dir) {
    final pb = ref.read(playbackProvider);
    final preview = dir >= 0 ? pb.nextTrack : pb.prevTrack;
    return (
      trackId: preview?.trackId,
      coverPath: _deriveAgileMediumCover(preview?.thumbCoverPath),
    );
  }

  void _startCoverRelaySwitch({
    required int dir,
    required double releaseDx,
    required bool pendingRemote,
    required int? outgoingTrackId,
    required String? outgoingCoverPath,
    required int? incomingTrackId,
    required String? incomingCoverPath,
  }) {
    final travel = _coverTravelPx;
    final normDir = dir >= 0 ? 1 : -1;
    _pendingSwipeFallbackTimer?.cancel();
    _coverDragResetCtrl.stop();

    setState(() {
      _horizontalSlideDir = normDir;
      _coverSlideDir = normDir;
      _outgoingTrackId = outgoingTrackId;
      _outgoingCoverPath = outgoingCoverPath;
      _incomingPeekTrackId = incomingTrackId;
      _incomingPeekCoverPath = incomingCoverPath;
      _coverSlideExitStartDx = releaseDx;
      _coverSlideIncomingStartDx = releaseDx + normDir * travel;
      _coverDragDx = 0.0;
      _coverSliding = true;
      _pendingSwipeSwitch = pendingRemote;
    });
    _coverSlideCtrl.forward(from: 0.0);

    if (pendingRemote) {
      _pendingSwipeFallbackTimer = Timer(const Duration(milliseconds: 520), () {
        if (!mounted || !_pendingSwipeSwitch) return;
        setState(() {
          _pendingSwipeSwitch = false;
          _incomingPeekCoverPath = null;
          _incomingPeekTrackId = null;
        });
      });
    }
  }

  void _onCoverPanStart(DragStartDetails _) {
    _coverDragResetCtrl.stop();
    _lyricsModeCtrl.stop();
    _coverAxis = _CoverDragAxis.none;
    _coverDragAccumX = 0.0;
    _coverDragAccumY = 0.0;
    _coverPullTickFired = false;
  }

  void _onCoverPanUpdate(DragUpdateDetails d) {
    _coverDragAccumX += d.delta.dx;
    _coverDragAccumY += d.delta.dy;

    if (_coverAxis == _CoverDragAxis.none) {
      final dist = math.sqrt(
        _coverDragAccumX * _coverDragAccumX +
            _coverDragAccumY * _coverDragAccumY,
      );
      if (dist < 10.0) return;
      if (_coverDragAccumX.abs() >= _coverDragAccumY.abs()) {
        _coverAxis = _CoverDragAxis.horizontalSkip;
      } else if (_coverDragAccumY > 0) {
        _coverAxis = _CoverDragAxis.pullDownLyrics;
        setState(() {
          _volumeBarOpen = false;
          _lyricsReversing = false;
        });
      } else {
        return;
      }
    }

    if (_coverAxis == _CoverDragAxis.horizontalSkip) {
      final maxDx = _lastStageWidth * 0.72;
      final nextDx = _coverDragAccumX.clamp(-maxDx, maxDx);
      final dir = nextDx <= 0 ? 1 : -1;
      final adj = _resolveAdjacentCover(dir);
      setState(() {
        _coverDragDx = nextDx;
        _horizontalSlideDir = dir;
        _incomingPeekTrackId = adj.trackId;
        _incomingPeekCoverPath = adj.coverPath;
      });
      return;
    }

    if (_coverAxis == _CoverDragAxis.pullDownLyrics) {
      final double travel = _lastLyricsVerticalTravel;
      final double nextVal = (_coverDragAccumY / travel).clamp(0.0, 1.0);
      if (!_coverPullTickFired && _coverDragAccumY >= 46.0) {
        _coverPullTickFired = true;
        WindChimeHaptics.tick();
      } else if (_coverPullTickFired && _coverDragAccumY < 36.0) {
        _coverPullTickFired = false;
      }
      // Exact 1:1 finger tracking directly into _lyricsModeCtrl (zero setState overhead!)
      _lyricsReversing = false;
      _lyricsModeCtrl.value = nextVal;
    }
  }

  void _onCoverPanEnd(DragEndDetails d) {
    final axis = _coverAxis;
    final dx = _coverDragDx;
    final accumY = _coverDragAccumY;
    final vx = d.velocity.pixelsPerSecond.dx;
    final vy = d.velocity.pixelsPerSecond.dy;

    _coverAxis = _CoverDragAxis.none;
    _coverDragAccumX = 0.0;
    _coverDragAccumY = 0.0;

    if (axis == _CoverDragAxis.horizontalSkip) {
      final pb = ref.read(playbackProvider);
      final curId = pb.track?.id;
      final curCover = pb.activeMediumCoverPath;
      if (dx <= -56.0 || (dx <= -28.0 && vx <= -340.0)) {
        final adj = _resolveAdjacentCover(1);
        WindChimeHaptics.impact();
        _startCoverRelaySwitch(
          dir: 1,
          releaseDx: dx,
          pendingRemote: true,
          outgoingTrackId: curId,
          outgoingCoverPath: curCover,
          incomingTrackId: adj.trackId,
          incomingCoverPath: adj.coverPath,
        );
        ref.read(playbackProvider.notifier).hintTrackSwitchDirection(1);
        unawaited(rust_pb.nextTrack());
      } else if (dx >= 56.0 || (dx >= 28.0 && vx >= 340.0)) {
        final adj = _resolveAdjacentCover(-1);
        WindChimeHaptics.impact();
        _startCoverRelaySwitch(
          dir: -1,
          releaseDx: dx,
          pendingRemote: true,
          outgoingTrackId: curId,
          outgoingCoverPath: curCover,
          incomingTrackId: adj.trackId,
          incomingCoverPath: adj.coverPath,
        );
        ref.read(playbackProvider.notifier).hintTrackSwitchDirection(-1);
        unawaited(rust_pb.prevTrack());
      } else {
        _coverDragResetStartDx = dx;
        if (dx.abs() > 0.1) {
          _coverDragResetCtrl.forward(from: 0.0);
        } else {
          setState(() => _coverDragDx = 0.0);
        }
      }
      return;
    }

    if (axis == _CoverDragAxis.pullDownLyrics) {
      final double cur = _lyricsModeCtrl.value.clamp(0.0, 1.0);
      final double vNorm = (vy / _lastLyricsVerticalTravel).clamp(-4.0, 4.5);
      final bool commit =
          (accumY >= 46.0 || cur >= 0.14 || vy >= 280.0) && vy > -180.0;
      if (commit) {
        setState(() {
          _lyricsReversing = false;
          _lyricsEnterPeakT = cur;
        });
        WindChimeHaptics.tap();
        _setLyricsProviderState(true);
        _animateLyricsTo(1.0, velocity: math.max(0.0, vNorm));
      } else {
        setState(() {
          _lyricsReversing = true;
          _lyricsExitMinT = cur;
        });
        _setLyricsProviderState(false);
        _animateLyricsTo(0.0, velocity: math.min(0.0, vNorm));
      }
    }
  }

  void _onCoverPanCancel() {
    final axis = _coverAxis;
    final dx = _coverDragDx;
    _coverAxis = _CoverDragAxis.none;
    _coverDragAccumX = 0.0;
    _coverDragAccumY = 0.0;
    if (axis == _CoverDragAxis.horizontalSkip) {
      _coverDragResetStartDx = dx;
      if (dx.abs() > 0.1) {
        _coverDragResetCtrl.forward(from: 0.0);
      } else {
        setState(() => _coverDragDx = 0.0);
      }
    } else if (axis == _CoverDragAxis.pullDownLyrics) {
      setState(() {
        _lyricsReversing = true;
        _lyricsExitMinT = _lyricsModeCtrl.value.clamp(0.0, 1.0);
      });
      _setLyricsProviderState(false);
      _animateLyricsTo(0.0);
    }
  }

  // -------------------------------------------------------------------------
  // Lyrics Mode Right-Edge Direct Vertical Volume Drag & Two-Finger Pinch Zoom
  // -------------------------------------------------------------------------

  void _animateLyricsCapVertReturn({double velocity = 0.0}) {
    final seq = ++_lyricsCapVertAnimSeq;
    if (_lyricsCapVertCtrl.value.abs() < 0.25 && velocity.abs() < 2.0) {
      _lyricsCapVertCtrl.value = 0.0;
      return;
    }
    final sim = SpringSimulation(
      AgileUiMotion.dockVertReturnSpring,
      _lyricsCapVertCtrl.value,
      0.0,
      velocity,
      tolerance: AgileUiMotion.dockOffsetTolerance,
    );
    unawaited(
      _lyricsCapVertCtrl.animateWith(sim).whenComplete(() {
        if (!mounted || seq != _lyricsCapVertAnimSeq) return;
        _lyricsCapVertCtrl.value = 0.0;
      }),
    );
  }

  void _pressLyricsCapDown(PointerDownEvent e) {
    if (_lyricsTitleScrubActive || _lyricsCapPressPointer != null) return;
    _lyricsCapPressPointer = e.pointer;
    _lyricsCapPressDownPos = e.position;
    _lyricsCapPressSeq++;
    unawaited(
      _lyricsCapPressScaleCtrl.animateTo(
        AgileUiMotion.discExpandedPressedScale,
        duration: AgileUiMotion.discPressDownDuration,
        curve: Curves.easeOutCubic,
      ),
    );
  }

  void _handleLyricsCapPointerMove(PointerMoveEvent e) {
    if (e.pointer != _lyricsCapPressPointer) return;
    final origin = _lyricsCapPressDownPos;
    if (origin != null && (e.position - origin).distance > 10.0) {
      _releaseLyricsCapPress();
    }
  }

  void _releaseLyricsCapPress({bool immediate = false}) {
    _lyricsCapPressPointer = null;
    _lyricsCapPressDownPos = null;
    final seq = ++_lyricsCapPressSeq;
    if (immediate) {
      _lyricsCapPressScaleCtrl.stop();
      _lyricsCapPressScaleCtrl.value = 1.0;
      return;
    }
    if ((_lyricsCapPressScaleCtrl.value - 1.0).abs() < 0.001 &&
        _lyricsCapPressScaleCtrl.velocity.abs() < 0.01) {
      _lyricsCapPressScaleCtrl.value = 1.0;
      return;
    }
    final sim = SpringSimulation(
      AgileUiMotion.discPressReleaseSpring,
      _lyricsCapPressScaleCtrl.value,
      1.0,
      0.0,
      tolerance: AgileUiMotion.discPressTolerance,
    );
    unawaited(
      _lyricsCapPressScaleCtrl.animateWith(sim).whenComplete(() {
        if (!mounted || seq != _lyricsCapPressSeq) return;
        _lyricsCapPressScaleCtrl.value = 1.0;
      }),
    );
  }

  void _onRightEdgeVolStart(DragStartDetails details) {
    if (_lyricsPinching) return;
    _edgeVolHideTimer?.cancel();
    unawaited(_refreshVolume());
    final ratio = _computeVolumeRatio(_vol);
    WindChimeHaptics.tap();
    setState(() {
      _edgeVolOnLeft = false;
      _edgeVolDragging = true;
      _edgeVolVisible = true;
      _edgeVolStartY = details.localPosition.dy;
      _edgeVolBaseRatio = ratio;
      _edgeVolVisualRatio = ratio;
      _lastEdgeHapticVol = _vol.current;
    });
  }

  void _onRightEdgeVolUpdate(DragUpdateDetails details) {
    if (_lyricsPinching || !_edgeVolDragging) return;
    final span = math.max(1, _vol.max - _vol.min);
    final deltaRatio = (_edgeVolStartY - details.localPosition.dy) / 180.0;
    final nextRatio = (_edgeVolBaseRatio + deltaRatio).clamp(0.0, 1.0);
    final nextVol = (_vol.min + nextRatio * span).round().clamp(
      _vol.min,
      _vol.max,
    );

    final bool changedVol = nextVol != _vol.current;
    if (changedVol) {
      _lastLocalVolumeEditAt = DateTime.now();
      if (nextVol <= _vol.min || nextVol >= _vol.max) {
        _lastEdgeHapticVol = nextVol;
        WindChimeHaptics.impact();
      } else {
        final int hapticStride = span <= 30
            ? 1
            : (span / 25).round().clamp(2, 5);
        if ((nextVol - _lastEdgeHapticVol).abs() >= hapticStride) {
          _lastEdgeHapticVol = nextVol;
          if (span > 30) {
            WindChimeHaptics.tickThrottled(minIntervalMs: 32);
          } else {
            WindChimeHaptics.tick();
          }
        }
      }
    }

    setState(() {
      _edgeVolVisualRatio = nextRatio;
      if (changedVol) {
        _vol = HardwareVolumeSnapshot(
          min: _vol.min,
          current: nextVol,
          max: _vol.max,
          stepUnit: _vol.stepUnit,
        );
      }
    });

    if (changedVol) {
      unawaited(WindChimePlatformBridge.instance.setSystemVolume(nextVol));
    }
  }

  void _onRightEdgeVolEnd() {
    _edgeVolDragging = false;
    _edgeVolHideTimer?.cancel();
    _edgeVolHideTimer = Timer(const Duration(milliseconds: 550), () {
      if (mounted && !_edgeVolDragging) {
        setState(() => _edgeVolVisible = false);
      }
    });
  }

  double _twoPointerDist() {
    final pts = _lyricsPointers.values.take(2).toList();
    if (pts.length < 2) return 0.0;
    return (pts[0] - pts[1]).distance;
  }

  void _handleLyricsPointerDown(PointerDownEvent e) {
    _lyricsPointers[e.pointer] = e.position;
    if (_lyricsPointers.length == 2) {
      _pinchHudTimer?.cancel();
      _edgeVolHideTimer?.cancel();
      final currentFont = ref.read(uiPrefsProvider).lyricsFontSize;
      setState(() {
        _lyricsPinching = true;
        _edgeVolDragging = false;
        _edgeVolVisible = false;
        _pinchStartDist = math.max(36.0, _twoPointerDist());
        _pinchBaseFontSize = currentFont;
        _pinchPreviewFontSize = currentFont;
        _lastPinchHapticPt = currentFont.round();
        _pinchHudVisible = true;
      });
      _pinchScaleNotifier.value = 1.0;
    }
  }

  void _handleLyricsPointerMove(PointerMoveEvent e) {
    if (!_lyricsPointers.containsKey(e.pointer)) return;
    _lyricsPointers[e.pointer] = e.position;
    if (!_lyricsPinching || _lyricsPointers.length < 2) return;

    final dist = math.max(12.0, _twoPointerDist());
    final rawFont = _pinchBaseFontSize * (dist / _pinchStartDist);
    final nextFont = rawFont.clamp(
      UiPrefsState.minLyricsFontSize,
      UiPrefsState.maxLyricsFontSize,
    );
    final rounded = nextFont.round();
    if (rounded != _lastPinchHapticPt) {
      _lastPinchHapticPt = rounded;
      WindChimeHaptics.tick();
    }
    // Match exact pixel font-size ratio so post-release layout matches preview 1:1!
    final double previewScale =
        agileLyricsFontPx(nextFont) / agileLyricsFontPx(_pinchBaseFontSize);
    _pinchScaleNotifier.value = previewScale.clamp(0.40, 2.50);
    if ((nextFont - _pinchPreviewFontSize).abs() >= 0.4) {
      setState(() => _pinchPreviewFontSize = nextFont);
    }
  }

  void _handleLyricsPointerEnd(int pointerId) {
    _lyricsPointers.remove(pointerId);
    if (_lyricsPinching && _lyricsPointers.length < 2) {
      final committed = _pinchPreviewFontSize
          .roundToDouble()
          .clamp(
            UiPrefsState.minLyricsFontSize,
            UiPrefsState.maxLyricsFontSize,
          );
      // Commit synchronously into Riverpod state BEFORE clearing `_lyricsPinching`
      // so the lyrics pane re-measures & anchors atomically in the exact same frame!
      unawaited(ref.read(uiPrefsProvider.notifier).setLyricsFontSize(committed));
      setState(() {
        _lyricsPinching = false;
        _pinchPreviewFontSize = committed;
        _pinchCommitSeq++;
      });
      _pinchScaleNotifier.value = 1.0;
      _pinchHudTimer?.cancel();
      _pinchHudTimer = Timer(const Duration(milliseconds: 500), () {
        if (mounted && !_lyricsPinching) {
          setState(() => _pinchHudVisible = false);
        }
      });
    }
  }

  // -------------------------------------------------------------------------
  // Misc Player Actions
  // -------------------------------------------------------------------------

  Future<void> _cyclePlayMode(PlayModeDto current, WindChimeL10n l10n) async {
    WindChimeHaptics.tap();
    final next = switch (current) {
      PlayModeDto.listLoop => PlayModeDto.singleLoop,
      PlayModeDto.singleLoop => PlayModeDto.shuffle,
      PlayModeDto.shuffle => PlayModeDto.sequential,
      PlayModeDto.sequential => PlayModeDto.listLoop,
    };
    await rust_pb.setPlayMode(mode: next);
    ref.read(toastProvider.notifier).show(l10n.playModeLabel(next));
  }

  IconData _playModeIcon(PlayModeDto mode) {
    return switch (mode) {
      PlayModeDto.singleLoop => Icons.repeat_one_rounded,
      PlayModeDto.listLoop => Icons.repeat_rounded,
      PlayModeDto.shuffle => Icons.shuffle_rounded,
      PlayModeDto.sequential => Icons.last_page_rounded,
    };
  }

  void _openSleepTimerSheet() {
    WindChimeHaptics.tap();
    showAgileSpringModalSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (_) => const _AgileSleepTimerSheet(),
    );
  }

  void _openPipelineSheet() {
    WindChimeHaptics.tap();
    showAgileSpringModalSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (_) => const _AgileAudioPipelineSheet(),
    );
  }

  Widget _buildEdgeGestureZone({required bool isLeft}) {
    return GestureDetector(
      key: ValueKey<String>(
        isLeft ? 'agile_lyrics_left_edge' : 'agile_lyrics_right_edge',
      ),
      behavior: HitTestBehavior.opaque,
      onTap: () {
        if (_lyricsPinching) return;
        WindChimeHaptics.tap();
        _exitLyricsMode();
      },
      onVerticalDragStart: isLeft ? null : _onRightEdgeVolStart,
      onVerticalDragUpdate: isLeft ? null : _onRightEdgeVolUpdate,
      onVerticalDragEnd: isLeft ? null : (_) => _onRightEdgeVolEnd(),
      onVerticalDragCancel: isLeft ? null : _onRightEdgeVolEnd,
      child: const SizedBox.expand(),
    );
  }

  Widget _buildVerticalEdgeVolumeBar(Color accent) {
    final ratio = _edgeVolDragging
        ? _edgeVolVisualRatio.clamp(0.0, 1.0)
        : _computeVolumeRatio(_vol);

    return IgnorePointer(
      child: AnimatedOpacity(
        opacity: _edgeVolVisible ? 1.0 : 0.0,
        duration: const Duration(milliseconds: 160),
        curve: Curves.easeOutCubic,
        child: AnimatedScale(
          scale: _edgeVolVisible ? 1.0 : 0.88,
          duration: const Duration(milliseconds: 180),
          curve: Curves.easeOutBack,
          child: Container(
            key: const ValueKey<String>('agile_edge_volume_bar'),
            width: 38,
            height: 196,
            padding: const EdgeInsets.symmetric(vertical: 12),
            decoration: BoxDecoration(
              color: Colors.black.withValues(alpha: 0.62),
              borderRadius: BorderRadius.circular(999),
              border: Border.all(
                color: Colors.white.withValues(alpha: 0.16),
                width: 1.0,
              ),
              boxShadow: const [
                BoxShadow(
                  color: Color.fromRGBO(0, 0, 0, 0.45),
                  blurRadius: 18,
                  offset: Offset(0, 6),
                ),
              ],
            ),
            child: Column(
              children: [
                Text(
                  '${_vol.current}',
                  style: const TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                    color: AgileUiColors.text,
                    fontFeatures: [FontFeature.tabularFigures()],
                  ),
                ),
                const SizedBox(height: 8),
                Expanded(
                  child: LayoutBuilder(
                    builder: (context, c) {
                      return Container(
                        width: 6,
                        decoration: BoxDecoration(
                          color: Colors.white.withValues(alpha: 0.18),
                          borderRadius: BorderRadius.circular(999),
                        ),
                        alignment: Alignment.bottomCenter,
                        child: Container(
                          width: 6,
                          height: c.maxHeight * ratio,
                          decoration: BoxDecoration(
                            color: accent,
                            borderRadius: BorderRadius.circular(999),
                          ),
                        ),
                      );
                    },
                  ),
                ),
                const SizedBox(height: 8),
                Icon(
                  _vol.current <= _vol.min
                      ? Icons.volume_off_rounded
                      : Icons.volume_up_rounded,
                  size: 16,
                  color: AgileUiColors.text,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildCircularSpinningVinyl({
    required String? coverPath,
    String? fallbackCoverPath,
    required double size,
    required double darkenOverlay,
    required List<BoxShadow>? shadows,
  }) {
    return RepaintBoundary(
      child: ValueListenableBuilder<double>(
        valueListenable: _effectiveVinylAngle,
        builder: (context, angle, child) {
          return Transform.rotate(angle: angle, child: child);
        },
        child: ClipOval(
          child: AgileCoverBox(
            coverPath: coverPath,
            fallbackCoverPath: fallbackCoverPath,
            size: size,
            borderRadius: size * 0.5,
            cacheWidth: 720,
            placeholderIconSize: (size * 0.22).clamp(18.0, 56.0),
            darkenOverlay: darkenOverlay,
            shadows: shadows,
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final track = ref.watch(playbackProvider.select((s) => s.track));
    final isPlaying = ref.watch(playbackProvider.select((s) => s.isPlaying));
    final playMode = ref.watch(playbackProvider.select((s) => s.playMode));
    final isFavorite = ref.watch(playbackProvider.select((s) => s.isFavorite));
    final coverPath = ref.watch(
      playbackProvider.select((s) => s.activeMediumCoverPath),
    );
    final thumbCoverPath = ref.watch(
      playbackProvider.select((s) => s.activeThumbCoverPath),
    );
    final dominantColors = ref.watch(
      playbackProvider.select((s) => s.dominantColors),
    );
    final timerState = ref.watch(sleepTimerProvider);
    final l10n = ref.watch(windChimeL10nProvider);
    final accent = Theme.of(context).colorScheme.primary;

    // React cleanly to external lyrics visibility updates (e.g. Back button in shell)
    // without restarting an animation already heading in the requested direction.
    ref.listen<bool>(
      shellNavigationProvider.select((s) => s.playerLyricsVisible),
      (prev, next) {
        if (_drivingLyricsFromSelf) return;
        if (next && _lyricsModeCtrl.value < 1.0) {
          _enterLyricsMode();
        } else if (!next && _lyricsModeCtrl.value > 0.0) {
          _exitLyricsMode();
        }
      },
    );

    final trackId = track?.id ?? 0;
    final hasTrack = track != null;
    final title = track?.title ?? l10n.unknownTrack;
    final artist = hasTrack
        ? l10n.localizeArtist(track.artistDisplay)
        : l10n.unknownArtist;

    // Seamless track-switch handoff for the horizontal circular cover relay!
    if (_lastObservedTrackId == null) {
      _lastObservedTrackId = trackId;
      _lastObservedCoverPath = coverPath;
    } else if (_lastObservedTrackId != trackId) {
      final prevId = _lastObservedTrackId;
      final prevCover = _lastObservedCoverPath;
      _lastObservedTrackId = trackId;
      _lastObservedCoverPath = coverPath;
      if (_pendingSwipeSwitch) {
        // Outgoing disc is already gliding out along finger trajectory;
        // swap the live incoming disc onto the new artwork without restarting!
        _pendingSwipeFallbackTimer?.cancel();
        _pendingSwipeSwitch = false;
        _incomingPeekTrackId = trackId;
        _incomingPeekCoverPath = coverPath;
      } else if (prevId != null && prevId != 0 && trackId != 0) {
        // Triggered externally (e.g. queue / media session / auto-next)
        final dir = _horizontalSlideDir >= 0 ? 1 : -1;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted) return;
          _startCoverRelaySwitch(
            dir: dir,
            releaseDx: 0.0,
            pendingRemote: false,
            outgoingTrackId: prevId,
            outgoingCoverPath: prevCover,
            incomingTrackId: trackId,
            incomingCoverPath: coverPath,
          );
        });
      }
    } else if (_lastObservedCoverPath != coverPath) {
      _lastObservedCoverPath = coverPath;
    }

    return LayoutBuilder(
      builder: (context, constraints) {
        final w = constraints.maxWidth;
        final h = constraints.maxHeight;
        _lastStageWidth = w;
        final media = MediaQuery.of(context);
        final topPad = math.max(media.padding.top, 34.0);
        final bottomPad = media.padding.bottom;

        // Shared coordinates across Default Mode, open/close flight, & Lyrics morph
        const double headerH = 48.0;
        final double headerTop = topPad + 6.0;
        final double headerBottom = headerTop + headerH;

        const double pipelineH = 34.0;
        const double progressH = 32.0;
        const double transportH = 72.0;
        const double titleBlockH = 56.0;
        final double bottomSafe = bottomPad + 22.0;

        final double pipelineTop = h - bottomSafe - pipelineH;
        final double progressTop = pipelineTop - 14.0 - progressH;
        final double transportTop = progressTop - 22.0 - transportH;
        final double titleTop = transportTop - 22.0 - titleBlockH;

        final double stageTop = headerBottom + 8.0;
        final double stageAvailH = math.max(160.0, titleTop - 18.0 - stageTop);
        final double coverSize = math
            .min(w - 52.0, math.min(w * 0.78, stageAvailH * 0.90))
            .clamp(160.0, 344.0);
        final double coverTop =
            stageTop + math.max(4.0, (stageAvailH - coverSize) * 0.40);
        final Rect targetCoverRect = Rect.fromLTWH(
          (w - coverSize) * 0.5,
          coverTop,
          coverSize,
          coverSize,
        );
        final Offset targetPlayCenter = Offset(
          w * 0.5,
          transportTop + transportH * 0.5,
        );

        final dockMetrics = AgileDockMetrics.compute(
          screenWidth: w,
          screenHeight: h,
          bottomInset: bottomPad,
        );
        final Rect closeCoverRect = dockMetrics.circleCoverRect(
          discOnRight: widget.discOnRight,
        );
        final Rect effectiveSourceCoverRect = widget.isOpen
            ? (widget.sourceCoverRect ?? closeCoverRect)
            : closeCoverRect;
        final Rect effectiveSourceOuterRect = widget.isOpen
            ? (widget.sourceCapsuleRect ??
                  effectiveSourceCoverRect.inflate(4.0))
            : closeCoverRect;
        final Offset sourcePlayCenter = effectiveSourceCoverRect.center;

        // Shared Music Circle coordinates for Lyrics Mode (100% identical to dock Expanded Mode!)
        final Rect lyricsCapRect = dockMetrics.expandedCapsuleRect(
          discOnRight: widget.discOnRight,
        );
        final Rect lyricsMiniCoverRect = dockMetrics.expandedCoverRect(
          discOnRight: widget.discOnRight,
        );
        _lastLyricsVerticalTravel =
            (lyricsMiniCoverRect.center.dy - targetCoverRect.center.dy)
                .abs()
                .clamp(180.0, 560.0);

        // Hoist heavy, animation-invariant subtrees OUTSIDE the 60Hz AnimatedBuilder
        // and isolate each in its own RepaintBoundary! Flutter sees `identical(old, new)`
        // on every frame of open/close and blits cached GPU textures (~0.1-0.2ms) instead
        // of re-running 3 radial shaders, ShaderMask, 12 per-row Gaussian blurs, or
        // relayouting AgileCoverBox on every single frame!
        final Widget cachedAmbientBackdrop = RepaintBoundary(
          child: _AgileAmbientGlowBackdrop(
            dominantColors: dominantColors,
            accentColor: accent,
            phaseListenable: _effectiveAmbientPhase,
          ),
        );

        final Widget cachedAlbumHeroVinyl = _buildCircularSpinningVinyl(
          coverPath: coverPath,
          fallbackCoverPath: thumbCoverPath,
          size: targetCoverRect.width,
          darkenOverlay: 0.0,
          shadows: null,
        );

        final Widget cachedLyricsHeroVinyl = _buildCircularSpinningVinyl(
          coverPath: coverPath,
          fallbackCoverPath: thumbCoverPath,
          size: lyricsMiniCoverRect.width,
          darkenOverlay: 0.0,
          shadows: null,
        );

        final Widget cachedTitleBlock = RepaintBoundary(
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Text(
                title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
                style: const TextStyle(
                  fontSize: 22,
                  fontWeight: FontWeight.w600,
                  height: 1.25,
                  color: AgileUiColors.text,
                ),
              ),
              const SizedBox(height: 5),
              Text(
                artist,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
                style: const TextStyle(
                  fontSize: 13.5,
                  color: AgileUiColors.textSub,
                ),
              ),
            ],
          ),
        );

        const Widget cachedProgressBar = RepaintBoundary(
          child: _AgileHairlineProgressBar(),
        );

        final Widget cachedAudioPipeline = RepaintBoundary(
          child: _AgileInlineAudioPipelineBar(onOpenDetail: _openPipelineSheet),
        );

        final Widget cachedLyricsStageBody = RepaintBoundary(
          child: Listener(
            behavior: HitTestBehavior.translucent,
            onPointerDown: _handleLyricsPointerDown,
            onPointerMove: _handleLyricsPointerMove,
            onPointerUp: (e) => _handleLyricsPointerEnd(e.pointer),
            onPointerCancel: (e) => _handleLyricsPointerEnd(e.pointer),
            child: Stack(
              fit: StackFit.expand,
              children: [
                _AgileAppleMusicLyricsPane(
                  key: const ValueKey<String>('agile_apple_lyrics_pane'),
                  revealAnimation: _lyricsModeCtrl,
                  isReversing: _lyricsReversing,
                  isPinching: _lyricsPinching,
                  pinchScale: _pinchScaleNotifier,
                  pinchCommitSeq: _pinchCommitSeq,
                  onExitToDefault: _exitLyricsMode,
                  onSwitchTrack: (dir) {
                    setState(() {
                      _horizontalSlideDir = dir;
                      _lyricsCapsuleSlideDir = dir;
                    });
                  },
                ),
                // Left 42px edge tap->return
                Positioned(
                  left: 0,
                  top: 0,
                  bottom: 0,
                  width: 42,
                  child: _buildEdgeGestureZone(isLeft: true),
                ),
                // Right 58px edge tap->return & direct vertical drag->volume
                Positioned(
                  right: 0,
                  top: 0,
                  bottom: 0,
                  width: 58,
                  child: _buildEdgeGestureZone(isLeft: false),
                ),
                // Vertical translucent relative volume indicator
                Positioned(
                  left: _edgeVolOnLeft ? 14 : null,
                  right: _edgeVolOnLeft ? null : 14,
                  top: 0,
                  bottom: 0,
                  child: Center(child: _buildVerticalEdgeVolumeBar(accent)),
                ),
                // Centered translucent pinch font-size HUD
                Positioned(
                  top: 12,
                  left: 0,
                  right: 0,
                  child: IgnorePointer(
                    child: Center(
                      child: AnimatedOpacity(
                        opacity: _pinchHudVisible ? 1.0 : 0.0,
                        duration: const Duration(milliseconds: 160),
                        child: Container(
                          key: const ValueKey<String>('agile_lyrics_pinch_hud'),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 14,
                            vertical: 6,
                          ),
                          decoration: BoxDecoration(
                            color: Colors.black.withValues(alpha: 0.68),
                            borderRadius: BorderRadius.circular(999),
                            border: Border.all(
                              color: Colors.white.withValues(alpha: 0.16),
                              width: 1.0,
                            ),
                          ),
                          child: Text(
                            '${_pinchPreviewFontSize.round()} pt',
                            style: const TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w700,
                              color: AgileUiColors.text,
                              fontFeatures: [FontFeature.tabularFigures()],
                            ),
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

        return AnimatedBuilder(
          animation: Listenable.merge([
            widget.animation,
            _lyricsModeCtrl,
            _lyricsRingRevealCtrl,
            _openRingRetractCtrl,
            _lyricsCapVertCtrl,
            _coverSlideCtrl,
          ]),
          builder: (context, _) {
            // Unbounded physical spring value (supports gentle open settle & close touchdown)
            final double rawT = widget.animation.value;
            final bool settled = widget.isSettled && widget.isOpen;
            final bool reversing = !widget.isOpen;
            if (!widget.isOpen && rawT <= 0.001) {
              return const SizedBox.shrink();
            }

            final double clampedT = rawT.clamp(0.0, 1.0);
            // Monotonic latch on open guarantees the fullscreen mask NEVER shrinks back
            // inward from the left or top screen edges after reaching 1.0!
            if (widget.isOpen && clampedT > _openMaskPeakT) {
              _openMaskPeakT = clampedT;
            }
            final double maskT = settled
                ? 1.0
                : (widget.isOpen ? _openMaskPeakT : clampedT);

            // Unbounded Default <-> Lyrics physical spring value with monotonic latches:
            // - Enter latch prevents diagonal backtrack on half-cycle 2 while enabling
            //   a unified downward elastic dip on BOTH the landing cover & bottom capsule.
            // - Exit latch prevents lyrics flicker & diagonal jerk on half-cycle 2 while
            //   delivering centered vertical + radial elastic bloom matching Album Open!
            final double rawLyricsT = _lyricsModeCtrl.value;
            final double clampedLyricsT = rawLyricsT.clamp(0.0, 1.0);
            if (_coverAxis == _CoverDragAxis.pullDownLyrics) {
              _lyricsEnterPeakT = clampedLyricsT;
              _lyricsExitMinT = clampedLyricsT;
            } else if (!_lyricsReversing) {
              if (clampedLyricsT > _lyricsEnterPeakT) {
                _lyricsEnterPeakT = clampedLyricsT;
              }
            } else {
              if (clampedLyricsT < _lyricsExitMinT) {
                _lyricsExitMinT = clampedLyricsT;
              }
            }
            final double morphL = (_coverAxis == _CoverDragAxis.pullDownLyrics)
                ? clampedLyricsT
                : (!_lyricsReversing ? _lyricsEnterPeakT : _lyricsExitMinT);
            final double rawL = morphL;

            // Rounded-rect expanding/shrinking mask over the deeply receded + blurred shell
            final Rect fullRect = Rect.fromLTWH(0, 0, w, h);
            final Rect curRect = settled
                ? fullRect
                : (Rect.lerp(effectiveSourceOuterRect, fullRect, maskT) ??
                      fullRect);
            final double maxR = math.max(
              0.0,
              math.min(curRect.width, curRect.height) * 0.5,
            );
            final double startCornerR = math.min(
              effectiveSourceOuterRect.width,
              effectiveSourceOuterRect.height,
            ) * 0.5;
            final double curRadius;
            if (settled || maskT >= 0.999) {
              curRadius = 0.0;
            } else if (maskT <= 0.82) {
              curRadius = (lerpDouble(
                        startCornerR,
                        34.0,
                        (maskT / 0.82).clamp(0.0, 1.0),
                      ) ??
                      startCornerR)
                  .clamp(0.0, maxR);
            } else {
              final edgeT = Curves.easeIn.transform(
                ((maskT - 0.82) / 0.18).clamp(0.0, 1.0),
              );
              curRadius = (lerpDouble(34.0, 0.0, edgeT) ?? 0.0).clamp(0.0, maxR);
            }

            // Open/Close Hero cover & Play icon:
            // - Mask latches monotonically at 1.0 (zero left/top edge pull-back).
            // - Album Mode: cover & Play icon glide up-center with crisp vertical + radial
            //   elastic rebound.
            // - Lyrics Mode (`rawL >= 0.99`): instead of sitting frozen in the corner while
            //   the mask & capsule move around it, the circular cover, Play/Pause icon,
            //   progress ring, and bottom capsule move as ONE lively elastic launch unit
            //   (lifting upward with radial breath on open -> soft landing cushion; gentle
            //   downward tuck on close)!
            final bool isLyricsOpenClose = rawL >= 0.99;
            final Rect openHeroEndRect = isLyricsOpenClose
                ? lyricsMiniCoverRect
                : targetCoverRect;
            final Offset openHeroEndPlay = isLyricsOpenClose
                ? lyricsMiniCoverRect.center
                : targetPlayCenter;
            final double openHeroEndPlaySize = isLyricsOpenClose ? 22.0 : 48.0;
            final bool fromExpandedOpen =
                widget.isOpen && widget.openedFromExpanded;

            final double heroPosT = maskT;
            final Rect rawOpenHeroRect =
                Rect.lerp(effectiveSourceCoverRect, openHeroEndRect, heroPosT) ??
                openHeroEndRect;

            final double lyricsHeroDy;
            final double lyricsHeroScale;
            if (isLyricsOpenClose && !settled) {
              if (widget.isOpen) {
                // Skew peak slightly later (`pow(maskT, 1.35)`) so the upward lift &
                // elastic radial bloom are unmistakably visible AFTER the mask opens
                // wide, then flow C1-continuously into the soft downward landing dip!
                final double launchBell = math.sin(
                  math.pow(maskT.clamp(0.0, 1.0), 1.35) * math.pi,
                );
                final double lyricsOpenOver = _openMaskPeakT >= 0.999
                    ? (rawT - 1.0)
                    : 0.0;
                lyricsHeroDy =
                    -22.0 * launchBell +
                    (lyricsOpenOver * 96.0).clamp(-5.5, 10.5);
                final double bloomAmp = fromExpandedOpen ? 0.10 : 0.18;
                lyricsHeroScale =
                    (1.0 +
                            bloomAmp * launchBell -
                            (lyricsOpenOver * 0.42).clamp(-0.03, 0.055))
                        .clamp(0.92, 1.20);
              } else {
                final double tuckBell = math.sin(maskT * math.pi);
                lyricsHeroDy = 8.0 * tuckBell;
                lyricsHeroScale = (1.0 - 0.07 * tuckBell).clamp(0.91, 1.02);
              }
            } else {
              lyricsHeroDy = 0.0;
              lyricsHeroScale = 1.0;
            }

            final bool albumOpenElastic =
                widget.isOpen && !isLyricsOpenClose && _openMaskPeakT >= 0.999;
            final double openOver = albumOpenElastic ? (rawT - 1.0) : 0.0;
            final double breathScale = isLyricsOpenClose
                ? lyricsHeroScale
                : (1.0 + openOver * 0.62).clamp(0.975, 1.052);
            final double coverVertElastic = isLyricsOpenClose
                ? lyricsHeroDy
                : (-openOver * 145.0).clamp(-14.0, 6.0);
            final double openHeroW = (rawOpenHeroRect.width * breathScale)
                .clamp(22.0, w * 1.06);
            final Rect openHeroRect = Rect.fromCenter(
              center: rawOpenHeroRect.center + Offset(0.0, coverVertElastic),
              width: openHeroW,
              height: openHeroW,
            );
            final double playVertElastic = isLyricsOpenClose
                ? lyricsHeroDy
                : (-openOver * 58.0).clamp(-6.0, 3.0);
            final double playScale = isLyricsOpenClose
                ? lyricsHeroScale
                : (1.0 + openOver * 0.50).clamp(0.97, 1.045);
            final Offset openHeroPlayPos =
                (Offset.lerp(sourcePlayCenter, openHeroEndPlay, heroPosT) ??
                    openHeroEndPlay) +
                Offset(0.0, playVertElastic);
            final double openHeroPlaySize =
                ((lerpDouble(22.0, openHeroEndPlaySize, heroPosT) ??
                            openHeroEndPlaySize) *
                        playScale)
                    .clamp(14.0, 62.0);
            final double openHeroPlayOpacity = fromExpandedOpen
                ? 1.0
                : Curves.easeOut.transform(
                    ((heroPosT - 0.14) / 0.56).clamp(0.0, 1.0),
                  );
            final double openHeroDarken = fromExpandedOpen
                ? (isLyricsOpenClose
                      ? 0.28
                      : (lerpDouble(
                                0.28,
                                0.0,
                                (heroPosT * 1.45).clamp(0.0, 1.0),
                              ) ??
                              0.0)
                          .clamp(0.0, 1.0))
                : (isLyricsOpenClose ? (0.28 * heroPosT) : 0.0);

            // Concentric open progress ring:
            // - Album Mode: retracts smoothly behind the expanding cover & fades out.
            // - Lyrics Mode: continuously hugs the circular cover in lockstep with
            //   `openHeroRect` so there is ZERO retract-and-pop blink on settled handoff!
            final double retractT = _openRingRetractCtrl.value.clamp(0.0, 1.0);
            final double startRingPad =
                ((effectiveSourceCoverRect.width / 50.0) * 3.0).clamp(2.2, 3.2);
            final double openRingPad = isLyricsOpenClose
                ? (3.0 * lyricsHeroScale)
                : (lerpDouble(
                        startRingPad,
                        -2.2,
                        Curves.easeOutQuad.transform(retractT),
                      ) ??
                      -2.2);
            final double openRingDiameter =
                (openHeroRect.width + openRingPad * 2.0).clamp(16.0, w * 1.12);
            final Rect openRingRect = Rect.fromCenter(
              center: openHeroRect.center,
              width: openRingDiameter,
              height: openRingDiameter,
            );
            final double openRingOpacity = (widget.isOpen && !settled)
                ? (isLyricsOpenClose
                      ? 1.0
                      : (1.0 -
                              Curves.easeInOut.transform(
                                ((retractT - 0.22) / 0.68).clamp(0.0, 1.0),
                              ))
                            .clamp(0.0, 1.0))
                : ((!settled && isLyricsOpenClose)
                      ? Curves.easeIn
                            .transform(((maskT - 0.08) / 0.55).clamp(0.0, 1.0))
                      : 0.0);

            // Default <-> Lyrics Morph Hero cover & Play icon:
            // - Enter (0 -> 1): once cover reaches dock (`_lyricsEnterPeakT >= 0.999`),
            //   cover + play icon + bottom capsule dip downward together with physical weight!
            // - Exit (1 -> 0): once cover reaches top (`_lyricsExitMinT <= 0.001`),
            //   pure centered vertical upward lift + subtle radial bloom matching Album Open!
            final bool lyricsMorphInFlight =
                _lyricsModeCtrl.isAnimating ||
                (morphL > 0.0005 && morphL < 0.9995);
            final bool showLyricsMorphHero = settled && lyricsMorphInFlight;
            final Rect rawMorphRect =
                Rect.lerp(targetCoverRect, lyricsMiniCoverRect, morphL) ??
                targetCoverRect;

            final bool enterRebounding =
                !_lyricsReversing &&
                _coverAxis != _CoverDragAxis.pullDownLyrics &&
                _lyricsEnterPeakT >= 0.999;
            final bool exitRebounding =
                _lyricsReversing &&
                _coverAxis != _CoverDragAxis.pullDownLyrics &&
                _lyricsExitMinT <= 0.001;

            final double downOver = enterRebounding ? (rawLyricsT - 1.0) : 0.0;
            final double upOver = exitRebounding ? (-rawLyricsT) : 0.0;

            final double lyricsDockDipY = (downOver * 125.0).clamp(-3.5, 13.0);
            final double downScale = (1.0 - downOver * 0.45).clamp(0.94, 1.02);
            final double upVertElastic = (-upOver * 140.0).clamp(-14.0, 5.0);
            final double upBreathScale = (1.0 + upOver * 0.52).clamp(
              0.98,
              1.048,
            );
            final double morphScale = enterRebounding
                ? downScale
                : (exitRebounding ? upBreathScale : 1.0);
            final double morphVertOffset = enterRebounding
                ? lyricsDockDipY
                : (exitRebounding ? upVertElastic : 0.0);

            final double morphW = (rawMorphRect.width * morphScale).clamp(
              22.0,
              w * 1.06,
            );
            final Rect morphCoverRect = Rect.fromCenter(
              center: rawMorphRect.center + Offset(0.0, morphVertOffset),
              width: morphW,
              height: morphW,
            );
            final double morphPlayVertOffset = enterRebounding
                ? lyricsDockDipY
                : (exitRebounding ? (-upOver * 55.0).clamp(-6.0, 2.5) : 0.0);
            final double morphPlayScale = exitRebounding
                ? (1.0 + upOver * 0.44).clamp(0.98, 1.040)
                : (enterRebounding ? downScale : 1.0);
            final Offset morphPlayPos =
                (Offset.lerp(
                      targetPlayCenter,
                      lyricsMiniCoverRect.center,
                      morphL,
                    ) ??
                    targetPlayCenter) +
                Offset(0.0, morphPlayVertOffset);
            final double morphPlaySize =
                ((lerpDouble(48.0, 22.0, morphL) ?? 48.0) * morphPlayScale)
                    .clamp(16.0, 58.0);
            final double morphDarken = (0.28 * morphL).clamp(0.0, 0.28);
            // Smooth dissolve of Expanded Mode mini title across first 16% of Album Mode Open
            // (In Lyrics Mode the real bottom capsule stays seamlessly at opacity 1.0!)
            final double expandedEchoOpacity =
                (!settled && fromExpandedOpen && !isLyricsOpenClose && maskT < 0.18)
                ? (1.0 - (maskT / 0.16)).clamp(0.0, 1.0)
                : 0.0;

            // Pure fade for all non-hero components (ZERO position/scale shift on open/close!)
            final double chromeOpacity = reversing
                ? Curves.easeIn.transform(
                    ((maskT - 0.14) / 0.66).clamp(0.0, 1.0),
                  )
                : Curves.easeOut.transform(
                    ((maskT - 0.12) / 0.70).clamp(0.0, 1.0),
                  );
            final double controlsOpacity =
                (1.0 - (morphL / 0.42).clamp(0.0, 1.0));
            final double topRightOpacity = controlsOpacity;
            // Smooth linear-morphL fade so capsule NEVER pops 0% -> 46% on frame 1!
            final double capsuleOpacity = Curves.easeOut.transform(
              ((morphL - 0.20) / 0.55).clamp(0.0, 1.0),
            );

            // Subtle direction-aware slide-bounce for inner chrome during Music Circle
            // expand & shrink (preserves exact relative layout between controls while
            // gliding along the bottom-right / bottom-left expand/collapse vector!).
            // - `discOnRight == true`: expands UP-LEFT (`-1, -1`), shrinks DOWN-RIGHT (`+1, +1`).
            // - `discOnRight == false`: expands UP-RIGHT (`+1, -1`), shrinks DOWN-LEFT (`-1, +1`).
            final double openExpandDirX = widget.discOnRight ? -1.0 : 1.0;
            final double chromeOpenOver =
                (widget.isOpen && !settled && _openMaskPeakT >= 0.999)
                ? (rawT - 1.0)
                : 0.0;
            final Offset chromeSlideOffset;
            if (settled) {
              chromeSlideOffset = Offset.zero;
            } else if (widget.isOpen) {
              final double remain =
                  1.0 - Curves.easeOutCubic.transform(maskT.clamp(0.0, 1.0));
              final double dx =
                  -openExpandDirX * 14.0 * remain +
                  openExpandDirX * (chromeOpenOver * 36.0).clamp(-3.5, 7.5);
              final double dy =
                  24.0 * remain +
                  (-chromeOpenOver * 68.0).clamp(-10.5, 3.5);
              chromeSlideOffset = Offset(dx, dy);
            } else {
              final double retreat = Curves.easeInCubic.transform(
                (1.0 - maskT.clamp(0.0, 1.0)),
              );
              chromeSlideOffset = Offset(
                -openExpandDirX * 14.0 * retreat,
                22.0 * retreat,
              );
            }

            // Synchronized Lyrics Mode bottom capsule geometry during open/close vs settled:
            // - Settled (or Default <-> Lyrics morph): full expanded width at exact dock rect.
            // - Circle -> Lyrics Open: unfolds smoothly outward from behind the circular cover!
            // - Expanded -> Lyrics Open: stays seamlessly full-width & opacity 1.0 from Frame 0!
            // - Lyrics Close: tucks cleanly back into Circle width in lockstep with `lyricsHeroDy`!
            final double liveLyricsCapExpandT = (settled || !isLyricsOpenClose)
                ? 1.0
                : (fromExpandedOpen
                      ? 1.0
                      : (reversing
                            ? Curves.easeInCubic.transform(maskT)
                            : Curves.easeOutCubic.transform(maskT)));
            final double liveLyricsCapW = (settled || !isLyricsOpenClose)
                ? lyricsCapRect.width
                : (lerpDouble(
                          AgileDockMetrics.dockHeight,
                          lyricsCapRect.width,
                          liveLyricsCapExpandT,
                        ) ??
                        lyricsCapRect.width)
                      .clamp(AgileDockMetrics.dockHeight, lyricsCapRect.width);
            final double liveLyricsCapLeft = widget.discOnRight
                ? (lyricsCapRect.right - liveLyricsCapW)
                : lyricsCapRect.left;
            final double liveLyricsCapTop =
                lyricsCapRect.top +
                (settled
                    ? (_lyricsCapVertCtrl.value + lyricsDockDipY)
                    : lyricsHeroDy);
            final double liveLyricsCapOpacity = (settled || !isLyricsOpenClose)
                ? capsuleOpacity
                : (fromExpandedOpen
                      ? 1.0
                      : (reversing
                            ? Curves.easeIn.transform(
                                ((maskT - 0.06) / 0.48).clamp(0.0, 1.0),
                              )
                            : Curves.easeOut.transform(
                                (maskT / 0.32).clamp(0.0, 1.0),
                              )));

            // Single invariant widget tree: NEVER remounts backdrop or lyrics when `settled` flips!
            // IMPORTANT GPU OPTIMIZATION: Do NOT wrap the entire multi-child Chrome Stack in
            // one giant full-screen `Opacity(chromeOpacity)` — doing so forces a 1080x2340
            // `saveLayer` every frame! Instead apply `Opacity` directly onto individual
            // `RepaintBoundary` leaves so Impeller blits cached textures with 0 extra saveLayers!
            final double headerAndDefaultOp = chromeOpacity.clamp(0.0, 1.0);
            final double lowerStackOp = (chromeOpacity * controlsOpacity).clamp(
              0.0,
              1.0,
            );
            final Widget innerFullScreenStage = Stack(
              fit: StackFit.expand,
              children: [
                // 1. Dark animated 3-color glowing backdrop (hoisted RepaintBoundary!)
                Positioned.fill(child: cachedAmbientBackdrop),

                // 2. Surrounding Player Chrome (direction-aware slide-bounce, zero full-screen saveLayer!)
                Positioned.fill(
                  child: Transform.translate(
                    offset: chromeSlideOffset,
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        // Top Bar: Collapse fixed; right actions cleanly fade out in Lyrics Mode
                        Positioned(
                          left: 14,
                          right: 14,
                          top: headerTop,
                          height: headerH,
                          child: Opacity(
                            opacity: headerAndDefaultOp,
                            child: RepaintBoundary(
                              child: Row(
                                children: [
                              AgileIconButton(
                                key: const ValueKey<String>(
                                  'agile_player_close',
                                ),
                                icon: Icons.keyboard_arrow_down_rounded,
                                iconSize: 28,
                                semanticLabel: l10n.back,
                                onTap: () {
                                  setState(() {
                                    _volumeBarOpen = false;
                                    _edgeVolVisible = false;
                                    _edgeVolDragging = false;
                                  });
                                  widget.onClose();
                                },
                              ),
                              const Spacer(),
                              IgnorePointer(
                                ignoring: rawL > 0.05,
                                child: Opacity(
                                  opacity: topRightOpacity,
                                  child: Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          GestureDetector(
                                            key: const ValueKey<String>(
                                              'agile_player_timer_btn',
                                            ),
                                            behavior: HitTestBehavior.opaque,
                                            onTap: _openSleepTimerSheet,
                                            child: AnimatedContainer(
                                              duration: const Duration(
                                                milliseconds: 180,
                                              ),
                                              height: 36,
                                              padding: EdgeInsets.symmetric(
                                                horizontal: timerState.active
                                                    ? 10
                                                    : 8,
                                              ),
                                              decoration: BoxDecoration(
                                                borderRadius:
                                                    BorderRadius.circular(999),
                                                color: timerState.active
                                                    ? accent.withValues(
                                                        alpha: 0.16,
                                                      )
                                                    : Colors.transparent,
                                              ),
                                              child: Row(
                                                mainAxisSize: MainAxisSize.min,
                                                children: [
                                                  Icon(
                                                    timerState.active
                                                        ? Icons.timer_rounded
                                                        : Icons.timer_outlined,
                                                    size: 21,
                                                    color: timerState.active
                                                        ? accent
                                                        : AgileUiColors.textSub,
                                                  ),
                                                  if (timerState.active) ...[
                                                    const SizedBox(width: 5),
                                                    Text(
                                                      (timerState
                                                                  .stopAfterCurrent &&
                                                              timerState
                                                                      .remainingSec ==
                                                                  0)
                                                          ? (l10n.isEn
                                                                ? 'End'
                                                                : '末曲')
                                                          : formatDurationMs(
                                                              timerState
                                                                      .remainingSec *
                                                                  1000,
                                                            ),
                                                      style: TextStyle(
                                                        fontSize: 11.5,
                                                        fontWeight:
                                                            FontWeight.w600,
                                                        color: accent,
                                                        fontFeatures: const [
                                                          FontFeature.tabularFigures(),
                                                        ],
                                                      ),
                                                    ),
                                                  ],
                                                ],
                                              ),
                                            ),
                                          ),
                                          const SizedBox(width: 4),
                                          AgileIconButton(
                                            key: const ValueKey<String>(
                                              'agile_player_lyrics_btn',
                                            ),
                                            size: 40,
                                            iconSize: 21,
                                            icon: Icons.lyrics_outlined,
                                            color: AgileUiColors.textSub,
                                            semanticLabel: l10n.isEn
                                                ? 'Lyrics'
                                                : '歌词',
                                            onTap: () {
                                              WindChimeHaptics.tap();
                                              _enterLyricsMode();
                                            },
                                          ),
                                          const SizedBox(width: 2),
                                          AgileIconButton(
                                            key: const ValueKey<String>(
                                              'agile_player_volume_btn',
                                            ),
                                            size: 40,
                                            iconSize: 22,
                                            icon: _vol.current <= _vol.min
                                                ? Icons.volume_off_rounded
                                                : Icons.volume_up_rounded,
                                            color: _volumeBarOpen
                                                ? accent
                                                : AgileUiColors.textSub,
                                            semanticLabel: l10n.isEn
                                                ? 'Volume'
                                                : '音量',
                                            onTap: () {
                                              WindChimeHaptics.tap();
                                              unawaited(_refreshVolume());
                                              setState(
                                                () => _volumeBarOpen =
                                                    !_volumeBarOpen,
                                              );
                                            },
                                          ),
                                        ],
                                    ),
                                  ),
                                ),
                            ],
                          ),
                            ),
                          ),
                        ),

                        // Permanently mounted Default Mode Circular Spinning Vinyl Cover Stage
                        // (eliminates 1-frame texture flash when spring settles at 1.0!).
                        Positioned.fromRect(
                          rect: targetCoverRect,
                          child: IgnorePointer(
                            ignoring:
                                !settled ||
                                (rawL > 0.01 &&
                                    _coverAxis != _CoverDragAxis.pullDownLyrics),
                            child: GestureDetector(
                              key: const ValueKey<String>('agile_cover_box'),
                              behavior: HitTestBehavior.opaque,
                              onTap: () {
                                WindChimeHaptics.tap();
                                _enterLyricsMode();
                              },
                              onPanStart: _onCoverPanStart,
                              onPanUpdate: _onCoverPanUpdate,
                              onPanEnd: _onCoverPanEnd,
                              onPanCancel: _onCoverPanCancel,
                              child: Opacity(
                                opacity:
                                    (settled &&
                                        !lyricsMorphInFlight &&
                                        morphL <= 0.0005)
                                    ? 1.0
                                    : 0.0,
                                child: Builder(
                                  builder: (context) {
                                    final double travel = _coverTravelPx;
                                    final double slideT = const Cubic(
                                      0.22,
                                      1.08,
                                      0.36,
                                      1.0,
                                    ).transform(
                                      _coverSlideCtrl.value.clamp(0.0, 1.0),
                                    );
                                    final bool draggingH =
                                        _coverAxis ==
                                            _CoverDragAxis.horizontalSkip ||
                                        (_coverDragDx.abs() > 0.1 &&
                                            !_coverSliding);

                                    Widget discFrame(
                                      String? artPath,
                                      double dx,
                                      double scale, {
                                      Key? key,
                                    }) {
                                      return Transform.translate(
                                        key: key,
                                        offset: Offset(dx, 0.0),
                                        child: Transform.scale(
                                          scale: scale,
                                          child: Container(
                                            decoration: const BoxDecoration(
                                              shape: BoxShape.circle,
                                              boxShadow: [
                                                BoxShadow(
                                                  color: Color.fromRGBO(
                                                    0,
                                                    0,
                                                    0,
                                                    0.62,
                                                  ),
                                                  offset: Offset(0, 22),
                                                  blurRadius: 62,
                                                ),
                                              ],
                                            ),
                                            child: _buildCircularSpinningVinyl(
                                              coverPath: artPath,
                                              fallbackCoverPath:
                                                  artPath == coverPath
                                                  ? thumbCoverPath
                                                  : null,
                                              size: targetCoverRect.width,
                                              darkenOverlay: 0.0,
                                              shadows: null,
                                            ),
                                          ),
                                        ),
                                      );
                                    }

                                    // 1. Active relay slide after swipe release or button skip
                                    if (_coverSliding) {
                                      final double outTarget =
                                          -_coverSlideDir * travel;
                                      final double outDx =
                                          lerpDouble(
                                            _coverSlideExitStartDx,
                                            outTarget,
                                            slideT,
                                          ) ??
                                          outTarget;
                                      final double inDx =
                                          lerpDouble(
                                            _coverSlideIncomingStartDx,
                                            0.0,
                                            slideT,
                                          ) ??
                                          0.0;
                                      final double outScale =
                                          (1.0 -
                                                  0.06 *
                                                      (outDx.abs() / travel)
                                                          .clamp(0.0, 1.0))
                                              .clamp(0.92, 1.0);
                                      final double inScale =
                                          (1.0 -
                                                  0.06 *
                                                      (inDx.abs() / travel)
                                                          .clamp(0.0, 1.0))
                                              .clamp(0.92, 1.0);
                                      final String? liveInArt =
                                          _pendingSwipeSwitch
                                          ? _incomingPeekCoverPath
                                          : coverPath;
                                      return Stack(
                                        clipBehavior: Clip.none,
                                        fit: StackFit.expand,
                                        children: [
                                          discFrame(
                                            _outgoingCoverPath,
                                            outDx,
                                            outScale,
                                            key: ValueKey<String>(
                                              'agile_vinyl_outgoing_${_outgoingTrackId ?? 0}',
                                            ),
                                          ),
                                          discFrame(
                                            liveInArt,
                                            inDx,
                                            inScale,
                                            key: ValueKey<String>(
                                              'agile_vinyl_incoming_${_incomingPeekTrackId ?? trackId}',
                                            ),
                                          ),
                                        ],
                                      );
                                    }

                                    // 2. Live 1:1 horizontal finger drag with adjacent disc peek
                                    if (draggingH) {
                                      final double dir = _coverDragDx <= 0
                                          ? 1.0
                                          : -1.0;
                                      final double curScale =
                                          (1.0 -
                                                  0.06 *
                                                      (_coverDragDx.abs() /
                                                              travel)
                                                          .clamp(0.0, 1.0))
                                              .clamp(0.92, 1.0);
                                      final double peekDx =
                                          _coverDragDx + dir * travel;
                                      final double peekScale =
                                          (1.0 -
                                                  0.06 *
                                                      (peekDx.abs() / travel)
                                                          .clamp(0.0, 1.0))
                                              .clamp(0.92, 1.0);
                                      return Stack(
                                        clipBehavior: Clip.none,
                                        fit: StackFit.expand,
                                        children: [
                                          discFrame(
                                            _incomingPeekCoverPath,
                                            peekDx,
                                            peekScale,
                                            key: ValueKey<String>(
                                              'agile_vinyl_peek_${_incomingPeekTrackId ?? 0}',
                                            ),
                                          ),
                                          discFrame(
                                            coverPath,
                                            _coverDragDx,
                                            curScale,
                                            key: ValueKey<String>(
                                              'agile_vinyl_$trackId',
                                            ),
                                          ),
                                        ],
                                      );
                                    }

                                    // 3. Resting or vertical pull-down circular vinyl
                                    return discFrame(
                                      coverPath,
                                      0.0,
                                      1.0,
                                      key: ValueKey<String>(
                                        'agile_vinyl_$trackId',
                                      ),
                                    );
                                  },
                                ),
                              ),
                            ),
                          ),
                        ),

                        // Inline Volume Slider capsule (Default Mode only)
                        if (rawL < 0.05)
                          Positioned(
                            left: 22,
                            right: 22,
                            top: headerBottom + 4,
                            child: IgnorePointer(
                              ignoring: !_volumeBarOpen,
                              child: AnimatedOpacity(
                                opacity: _volumeBarOpen ? 1.0 : 0.0,
                                duration: const Duration(milliseconds: 180),
                                curve: Curves.easeOutCubic,
                                child: AnimatedScale(
                                  alignment: Alignment.topRight,
                                  scale: _volumeBarOpen ? 1.0 : 0.90,
                                  duration: const Duration(milliseconds: 260),
                                  curve: AgileUiMotion.springOvershoot,
                                  child: AnimatedSlide(
                                    offset: _volumeBarOpen
                                        ? Offset.zero
                                        : const Offset(0, -0.25),
                                    duration: const Duration(milliseconds: 260),
                                    curve: AgileUiMotion.springOvershoot,
                                    child: Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 14,
                                      vertical: 4,
                                    ),
                                    decoration: BoxDecoration(
                                      color: AgileUiColors.menuBg,
                                      borderRadius: BorderRadius.circular(18),
                                      border: Border.all(
                                        color: AgileUiColors.line,
                                        width: 1.0,
                                      ),
                                      boxShadow: const [
                                        BoxShadow(
                                          color: Color.fromRGBO(0, 0, 0, 0.55),
                                          blurRadius: 24,
                                          offset: Offset(0, 8),
                                        ),
                                      ],
                                    ),
                                    child: Row(
                                      children: [
                                        const Icon(
                                          Icons.volume_down_rounded,
                                          size: 18,
                                          color: AgileUiColors.textSub,
                                        ),
                                        Expanded(
                                          child: SliderTheme(
                                            data: SliderTheme.of(context)
                                                .copyWith(
                                                  trackHeight: 3.0,
                                                  activeTrackColor: accent,
                                                  inactiveTrackColor:
                                                      AgileUiColors
                                                          .surfaceActive,
                                                  thumbColor:
                                                      AgileUiColors.text,
                                                  thumbShape:
                                                      const RoundSliderThumbShape(
                                                        enabledThumbRadius: 6.5,
                                                      ),
                                                  overlayShape:
                                                      const RoundSliderOverlayShape(
                                                        overlayRadius: 14,
                                                      ),
                                                ),
                                            child: Slider(
                                              value: _vol.current
                                                  .toDouble()
                                                  .clamp(
                                                    _vol.min.toDouble(),
                                                    math
                                                        .max(
                                                          _vol.max,
                                                          _vol.min + 1,
                                                        )
                                                        .toDouble(),
                                                  ),
                                              min: _vol.min.toDouble(),
                                              max: math
                                                  .max(_vol.max, _vol.min + 1)
                                                  .toDouble(),
                                              onChanged: (v) {
                                                final next = v.round();
                                                if (next == _vol.current) {
                                                  return;
                                                }
                                                _lastLocalVolumeEditAt =
                                                    DateTime.now();
                                                final span = math.max(
                                                  1,
                                                  _vol.max - _vol.min,
                                                );
                                                if (next <= _vol.min ||
                                                    next >= _vol.max) {
                                                  _lastSliderHapticVol = next;
                                                  WindChimeHaptics.impact();
                                                } else if (span > 30) {
                                                  final stride = (span / 25)
                                                      .round()
                                                      .clamp(2, 5);
                                                  if ((next -
                                                              _lastSliderHapticVol)
                                                          .abs() >=
                                                      stride) {
                                                    _lastSliderHapticVol = next;
                                                    WindChimeHaptics.tickThrottled(
                                                      minIntervalMs: 32,
                                                    );
                                                  }
                                                } else {
                                                  _lastSliderHapticVol = next;
                                                  WindChimeHaptics.tick();
                                                }
                                                setState(
                                                  () => _vol =
                                                      HardwareVolumeSnapshot(
                                                        min: _vol.min,
                                                        current: next,
                                                        max: _vol.max,
                                                        stepUnit: _vol.stepUnit,
                                                      ),
                                                );
                                                unawaited(
                                                  WindChimePlatformBridge
                                                      .instance
                                                      .setSystemVolume(next),
                                                );
                                              },
                                            ),
                                          ),
                                        ),
                                        SizedBox(
                                          width: 34,
                                          child: Text(
                                            '${_vol.current}',
                                            textAlign: TextAlign.right,
                                            style: const TextStyle(
                                              fontSize: 12,
                                              fontWeight: FontWeight.w600,
                                              color: AgileUiColors.textSub,
                                              fontFeatures: [
                                                FontFeature.tabularFigures(),
                                              ],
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
                          ),

                        // Default Mode Lower Stack (clean fade with gentle drift in Lyrics morph)
                        Positioned.fill(
                          child: IgnorePointer(
                            ignoring: rawL > 0.05 || !settled,
                            child: Opacity(
                              opacity: lowerStackOp,
                              child: Transform.translate(
                                offset: Offset(0, 10.0 * morphL),
                                child: RepaintBoundary(
                                  child: Stack(
                                    fit: StackFit.expand,
                                    children: [
                                      // Title & Artist
                                      Positioned(
                                        left: 28,
                                        right: 28,
                                        top: titleTop,
                                        height: titleBlockH,
                                        child: cachedTitleBlock,
                                      ),

                                      // 5-Control Transport Row
                                      Positioned(
                                        left: 22,
                                        right: 22,
                                        top: transportTop,
                                        height: transportH,
                                        child: Center(
                                          child: ConstrainedBox(
                                            constraints: const BoxConstraints(
                                              maxWidth: 388,
                                            ),
                                            child: Row(
                                              mainAxisAlignment:
                                                  MainAxisAlignment
                                                      .spaceBetween,
                                              children: [
                                                AgileIconButton(
                                                  size: 46,
                                                  iconSize: 24,
                                                  icon: _playModeIcon(playMode),
                                                  semanticLabel: l10n
                                                      .playModeLabel(playMode),
                                                  onTap: () => unawaited(
                                                    _cyclePlayMode(
                                                      playMode,
                                                      l10n,
                                                    ),
                                                  ),
                                                ),
                                                AgileIconButton(
                                                  size: 48,
                                                  iconSize: 32,
                                                  icon: Icons
                                                      .skip_previous_rounded,
                                                  semanticLabel: l10n.prevTrack,
                                                  onTap: !hasTrack
                                                      ? null
                                                      : () {
                                                          final pb = ref.read(
                                                            playbackProvider,
                                                          );
                                                          final adj =
                                                              _resolveAdjacentCover(
                                                                -1,
                                                              );
                                                          WindChimeHaptics
                                                              .impact();
                                                          _startCoverRelaySwitch(
                                                            dir: -1,
                                                            releaseDx: 0.0,
                                                            pendingRemote: true,
                                                            outgoingTrackId:
                                                                pb.track?.id,
                                                            outgoingCoverPath: pb
                                                                .activeMediumCoverPath,
                                                            incomingTrackId:
                                                                adj.trackId,
                                                            incomingCoverPath:
                                                                adj.coverPath,
                                                          );
                                                          ref
                                                              .read(
                                                                playbackProvider
                                                                    .notifier,
                                                              )
                                                              .hintTrackSwitchDirection(
                                                                -1,
                                                              );
                                                          unawaited(
                                                            rust_pb.prevTrack(),
                                                          );
                                                        },
                                                ),
                                                Opacity(
                                                  opacity:
                                                      (settled &&
                                                          !lyricsMorphInFlight &&
                                                          morphL <= 0.0005)
                                                      ? 1.0
                                                      : 0.0,
                                                  child: _AgileMainPlayButton(
                                                    isPlaying: isPlaying,
                                                    enabled: hasTrack,
                                                    onTap: () {
                                                      WindChimeHaptics.impact();
                                                      unawaited(
                                                        rust_pb
                                                            .togglePlayPause(),
                                                      );
                                                    },
                                                  ),
                                                ),
                                                AgileIconButton(
                                                  size: 48,
                                                  iconSize: 32,
                                                  icon: Icons.skip_next_rounded,
                                                  semanticLabel: l10n.nextTrack,
                                                  onTap: !hasTrack
                                                      ? null
                                                      : () {
                                                          final pb = ref.read(
                                                            playbackProvider,
                                                          );
                                                          final adj =
                                                              _resolveAdjacentCover(
                                                                1,
                                                              );
                                                          WindChimeHaptics
                                                              .impact();
                                                          _startCoverRelaySwitch(
                                                            dir: 1,
                                                            releaseDx: 0.0,
                                                            pendingRemote: true,
                                                            outgoingTrackId:
                                                                pb.track?.id,
                                                            outgoingCoverPath: pb
                                                                .activeMediumCoverPath,
                                                            incomingTrackId:
                                                                adj.trackId,
                                                            incomingCoverPath:
                                                                adj.coverPath,
                                                          );
                                                          ref
                                                              .read(
                                                                playbackProvider
                                                                    .notifier,
                                                              )
                                                              .hintTrackSwitchDirection(
                                                                1,
                                                              );
                                                          unawaited(
                                                            rust_pb.nextTrack(),
                                                          );
                                                        },
                                                ),
                                                AgileIconButton(
                                                  size: 46,
                                                  iconSize: 25,
                                                  icon: Icons.favorite_rounded,
                                                  color: isFavorite
                                                      ? accent
                                                      : AgileUiColors.text,
                                                  semanticLabel: isFavorite
                                                      ? l10n.unlike
                                                      : l10n.like,
                                                  onTap: !hasTrack
                                                      ? null
                                                      : () {
                                                          WindChimeHaptics
                                                              .tap();
                                                          unawaited(
                                                            ref
                                                                .read(
                                                                  engineControllerProvider,
                                                                )
                                                                .toggleCurrentFavorite(),
                                                          );
                                                        },
                                                ),
                                              ],
                                            ),
                                          ),
                                        ),
                                      ),

                                      // Hairline Progress Bar
                                      Positioned(
                                        left: 24,
                                        right: 24,
                                        top: progressTop,
                                        height: progressH,
                                        child: Center(
                                          child: ConstrainedBox(
                                            constraints: const BoxConstraints(
                                              maxWidth: 388,
                                            ),
                                            child: cachedProgressBar,
                                          ),
                                        ),
                                      ),

                                      // Audio Signal Path
                                      Positioned(
                                        left: 24,
                                        right: 24,
                                        top: pipelineTop,
                                        height: pipelineH,
                                        child: Center(
                                          child: cachedAudioPipeline,
                                        ),
                                      ),
                                  ],
                                ),
                                ),
                              ),
                            ),
                          ),
                        ),

                        // Apple Music Big-Font Lyrics Stage + Direct Right-Edge Volume + Pinch Zoom
                        // `Opacity(headerAndDefaultOp)` wraps the SINGLE `RepaintBoundary` leaf
                        // (`cachedLyricsStageBody`), so Open/Close composites 1 cached GPU texture
                        // quad with ZERO full-screen saveLayer & ZERO per-row blur re-execution!
                        if (rawL > 0.001)
                          Positioned(
                            left: 0,
                            right: 0,
                            top: headerBottom + 4.0,
                            bottom: h - lyricsCapRect.top + 10.0,
                            child: IgnorePointer(
                              ignoring: !settled || rawL < 0.72,
                              child: Opacity(
                                opacity: headerAndDefaultOp,
                                child: cachedLyricsStageBody,
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),

                // 2.2 Permanent Title-Expanded Mini-Disc Capsule in Lyrics Mode:
                // Lives OUTSIDE `chromeSlideOffset` / `chromeOpacity` so during Lyrics Mode
                // Open & Close it moves in 100% pixel lockstep with `openHeroRect` &
                // `openRingRect` as ONE cohesive elastic launch/tuck unit!
                if (rawL > 0.001 && liveLyricsCapOpacity > 0.005)
                  Positioned(
                    left: liveLyricsCapLeft,
                    top: liveLyricsCapTop,
                    width: liveLyricsCapW,
                    height: lyricsCapRect.height,
                    child: IgnorePointer(
                      ignoring: !settled || rawL < 0.72,
                      child: Opacity(
                        opacity: liveLyricsCapOpacity.clamp(0.0, 1.0),
                        child: RepaintBoundary(
                          child: Listener(
                          behavior: HitTestBehavior.translucent,
                          onPointerDown: _pressLyricsCapDown,
                          onPointerMove: _handleLyricsCapPointerMove,
                          onPointerUp: (e) {
                            if (e.pointer == _lyricsCapPressPointer) {
                              _releaseLyricsCapPress();
                            }
                          },
                          onPointerCancel: (e) {
                            if (e.pointer == _lyricsCapPressPointer) {
                              _releaseLyricsCapPress();
                            }
                          },
                          child: GestureDetector(
                            behavior: HitTestBehavior.translucent,
                            onVerticalDragStart: (_) {
                              _releaseLyricsCapPress();
                              if (!_lyricsTitleScrubActive) {
                                _lyricsCapVertAnimSeq++;
                                _lyricsCapVertCtrl.stop();
                                _lyricsCapDragAccumY = 0.0;
                                _lyricsCapVertTickFired = false;
                              }
                            },
                            onVerticalDragUpdate: (d) {
                              if (_lyricsTitleScrubActive) return;
                              _lyricsCapDragAccumY += d.delta.dy;
                              final double absY = _lyricsCapDragAccumY.abs();
                              final double signY = _lyricsCapDragAccumY >= 0.0
                                  ? 1.0
                                  : -1.0;
                              _lyricsCapVertCtrl.value =
                                  signY *
                                  20.0 *
                                  (1.0 - math.exp(-(absY / 68.0) * 2.2));
                              if (!_lyricsCapVertTickFired && absY >= 28.0) {
                                _lyricsCapVertTickFired = true;
                                WindChimeHaptics.tick();
                              } else if (_lyricsCapVertTickFired &&
                                  absY < 22.0) {
                                _lyricsCapVertTickFired = false;
                              }
                            },
                            onVerticalDragEnd: (d) {
                              final double dy = _lyricsCapDragAccumY;
                              final double vy = d.primaryVelocity ?? 0.0;
                              _lyricsCapDragAccumY = 0.0;
                              _lyricsCapVertTickFired = false;
                              _animateLyricsCapVertReturn(
                                velocity: (vy * 0.20).clamp(-240.0, 240.0),
                              );
                              if (_lyricsTitleScrubActive) return;
                              if (dy <= -24.0 ||
                                  (dy <= -14.0 && vy <= -260.0)) {
                                WindChimeHaptics.impact();
                                setState(() {
                                  _lyricsCapsuleSlideDir = 1;
                                  _horizontalSlideDir = 1;
                                });
                                ref
                                    .read(playbackProvider.notifier)
                                    .hintTrackSwitchDirection(1);
                                unawaited(rust_pb.nextTrack());
                              } else if (dy >= 24.0 ||
                                  (dy >= 14.0 && vy >= 260.0)) {
                                WindChimeHaptics.impact();
                                setState(() {
                                  _lyricsCapsuleSlideDir = -1;
                                  _horizontalSlideDir = -1;
                                });
                                ref
                                    .read(playbackProvider.notifier)
                                    .hintTrackSwitchDirection(-1);
                                unawaited(rust_pb.prevTrack());
                              }
                            },
                            onVerticalDragCancel: () {
                              _lyricsCapDragAccumY = 0.0;
                              _lyricsCapVertTickFired = false;
                              _animateLyricsCapVertReturn();
                            },
                            child: AnimatedBuilder(
                              animation: _lyricsCapPressScaleCtrl,
                              builder: (context, child) {
                                final double s = _lyricsCapPressScaleCtrl.value
                                    .clamp(0.86, 1.06);
                                return Transform.scale(scale: s, child: child);
                              },
                              child: AgileMiniDiscCapsule(
                                keyPrefix: 'agile_lyrics_disc',
                                vinylAngle: _effectiveVinylAngle,
                                expanded: true,
                                expandProgress: liveLyricsCapExpandT,
                                discOnRight: widget.discOnRight,
                                hideHeroCoverAndIcon:
                                    !settled ||
                                    lyricsMorphInFlight ||
                                    morphL < 0.9995,
                                ringRevealOverride:
                                    (settled &&
                                        !_lyricsReversing &&
                                        morphL >= 0.94)
                                    ? _lyricsRingRevealCtrl.value
                                    : 0.0,
                                slideDirectionHint: _lyricsCapsuleSlideDir,
                                onTitleScrubActiveChanged: (active) {
                                  if (active) {
                                    _releaseLyricsCapPress();
                                  }
                                  if (_lyricsTitleScrubActive != active &&
                                      mounted) {
                                    setState(() {
                                      _lyricsTitleScrubActive = active;
                                      if (active) {
                                        _lyricsCapDragAccumY = 0.0;
                                        _lyricsCapVertTickFired = false;
                                      }
                                    });
                                    if (active) {
                                      _animateLyricsCapVertReturn();
                                    }
                                  }
                                },
                                onTapCircle: () {
                                  WindChimeHaptics.impact();
                                  unawaited(rust_pb.togglePlayPause());
                                },
                                onTapInfoArea: () {
                                  WindChimeHaptics.tap();
                                  _exitLyricsMode();
                                },
                              ),
                            ),
                          ),
                        ),
                        ),
                      ),
                    ),
                  ),

                // 2.5 Expanded-mode mini title smooth dissolve on frame 0..16% of Open
                if (expandedEchoOpacity > 0.005)
                  Positioned.fromRect(
                    rect: effectiveSourceOuterRect,
                    child: IgnorePointer(
                      child: Opacity(
                        opacity: expandedEchoOpacity,
                        child: Padding(
                          padding: EdgeInsets.only(
                            left: widget.discOnRight ? 12.0 : 60.0,
                            right: widget.discOnRight ? 60.0 : 12.0,
                          ),
                          child: Column(
                            mainAxisAlignment: MainAxisAlignment.center,
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                title,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w600,
                                  color: AgileUiColors.text,
                                ),
                              ),
                              const SizedBox(height: 1.5),
                              Text(
                                artist,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  fontSize: 10,
                                  color: AgileUiColors.textSub,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),

                // 2.7 Concentric Open/Close Progress Ring:
                // - Album Mode open: shrinks inward behind expanding cover -> fades out.
                // - Lyrics Mode open/close: continuously hugs `openHeroRect` (zero blink!).
                if (!settled && openRingOpacity > 0.005)
                  Positioned.fromRect(
                    key: const ValueKey<String>('agile_open_retract_ring'),
                    rect: openRingRect,
                    child: IgnorePointer(
                      child: Opacity(
                        opacity: openRingOpacity,
                        child: AgileMiniDiscRing(
                          accentColor: accent,
                          isPlaying: isPlaying,
                        ),
                      ),
                    ),
                  ),

                // 3. Flying Open/Close Hero Circular Cover (GPU-scaled cached RepaintBoundary,
                // zero per-frame layout reflow, zero dynamic 60px BoxShadow blur-mask churn!)
                if (!settled)
                  Positioned.fromRect(
                    key: const ValueKey<String>('agile_open_hero_cover'),
                    rect: openHeroRect,
                    child: IgnorePointer(
                      child: _AgileGpuScaledHeroVinyl(
                        baseSize: isLyricsOpenClose
                            ? lyricsMiniCoverRect.width
                            : targetCoverRect.width,
                        currentSize: openHeroRect.width,
                        darkenOverlay: openHeroDarken,
                        shadowOpacity: isLyricsOpenClose
                            ? 0.0
                            : (0.55 * clampedT),
                        shadowOffsetY: 22.0 * clampedT,
                        child: isLyricsOpenClose
                            ? cachedLyricsHeroVinyl
                            : cachedAlbumHeroVinyl,
                      ),
                    ),
                  ),

                // 4. Flying Open/Close Hero White Play/Pause Icon
                if (!settled && openHeroPlayOpacity > 0.005)
                  Positioned(
                    left: openHeroPlayPos.dx - openHeroPlaySize * 0.65,
                    top: openHeroPlayPos.dy - openHeroPlaySize * 0.65,
                    width: openHeroPlaySize * 1.3,
                    height: openHeroPlaySize * 1.3,
                    child: IgnorePointer(
                      child: Opacity(
                        opacity: openHeroPlayOpacity.clamp(0.0, 1.0),
                        child: Center(
                          child: Icon(
                            isPlaying
                                ? Icons.pause_rounded
                                : Icons.play_arrow_rounded,
                            size: openHeroPlaySize,
                            color: Colors.white,
                            shadows: [
                              Shadow(
                                color: Color.fromRGBO(
                                  0,
                                  0,
                                  0,
                                  0.55 * (1.0 - clampedT),
                                ),
                                offset: const Offset(0, 1),
                                blurRadius: 3,
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),

                // 5. Flying Default <-> Lyrics Morph Circular Cover (GPU-scaled, zero relayout!)
                if (showLyricsMorphHero)
                  Positioned.fromRect(
                    key: const ValueKey<String>('agile_lyrics_morph_cover'),
                    rect: morphCoverRect,
                    child: IgnorePointer(
                      child: _AgileGpuScaledHeroVinyl(
                        baseSize: targetCoverRect.width,
                        currentSize: morphCoverRect.width,
                        darkenOverlay: morphDarken,
                        shadowOpacity: 0.52 * (1.0 - morphL),
                        shadowOffsetY: 18.0 * (1.0 - morphL),
                        child: cachedAlbumHeroVinyl,
                      ),
                    ),
                  ),

                // 6. Flying Default <-> Lyrics Morph Play/Pause Icon
                if (showLyricsMorphHero)
                  Positioned(
                    left: morphPlayPos.dx - morphPlaySize * 0.65,
                    top: morphPlayPos.dy - morphPlaySize * 0.65,
                    width: morphPlaySize * 1.3,
                    height: morphPlaySize * 1.3,
                    child: IgnorePointer(
                      child: Center(
                        child: Icon(
                          isPlaying
                              ? Icons.pause_rounded
                              : Icons.play_arrow_rounded,
                          size: morphPlaySize,
                          color: Colors.white,
                        ),
                      ),
                    ),
                  ),
              ],
            );

            return ClipRRect(
              key: const ValueKey<String>('agile_player_mask_clip'),
              clipper: _AgileDynamicMaskClipper(
                rect: curRect,
                radius: curRadius,
              ),
              clipBehavior: (settled || maskT >= 0.999)
                  ? Clip.none
                  : Clip.antiAlias,
              child: innerFullScreenStage,
            );
          },
        );
      },
    );
  }
}

/// Zero-relayout, zero-Gaussian-blur-churn flying circular vinyl wrapper:
/// keeps the inner [RepaintBoundary] vinyl fixed at [baseSize] via [OverflowBox]
/// and scales it purely on the GPU with [Transform.scale], while rendering a soft
/// circular drop shadow as a single zero-blur [RadialGradient] quad!
class _AgileGpuScaledHeroVinyl extends StatelessWidget {
  const _AgileGpuScaledHeroVinyl({
    required this.baseSize,
    required this.currentSize,
    required this.darkenOverlay,
    required this.shadowOpacity,
    required this.shadowOffsetY,
    required this.child,
  });

  final double baseSize;
  final double currentSize;
  final double darkenOverlay;
  final double shadowOpacity;
  final double shadowOffsetY;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final double safeBase = math.max(1.0, baseSize);
    final double scale = (currentSize / safeBase).clamp(0.05, 4.0);
    final double shadowDiameter = currentSize * 1.46;

    return Stack(
      clipBehavior: Clip.none,
      alignment: Alignment.center,
      children: [
        if (shadowOpacity > 0.01)
          Positioned(
            left: (currentSize - shadowDiameter) * 0.5,
            top: (currentSize - shadowDiameter) * 0.5 + shadowOffsetY,
            width: shadowDiameter,
            height: shadowDiameter,
            child: DecoratedBox(
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                gradient: RadialGradient(
                  colors: [
                    Color.fromRGBO(0, 0, 0, shadowOpacity.clamp(0.0, 0.75)),
                    Color.fromRGBO(
                      0,
                      0,
                      0,
                      (shadowOpacity * 0.52).clamp(0.0, 0.45),
                    ),
                    Color.fromRGBO(
                      0,
                      0,
                      0,
                      (shadowOpacity * 0.14).clamp(0.0, 0.15),
                    ),
                    const Color.fromRGBO(0, 0, 0, 0.0),
                  ],
                  stops: const [0.0, 0.52, 0.78, 1.0],
                ),
              ),
            ),
          ),
        Transform.scale(
          scale: scale,
          child: OverflowBox(
            minWidth: safeBase,
            maxWidth: safeBase,
            minHeight: safeBase,
            maxHeight: safeBase,
            child: child,
          ),
        ),
        if (darkenOverlay > 0.005)
          Positioned.fill(
            child: ClipOval(
              child: ColoredBox(
                color: Colors.black.withValues(
                  alpha: darkenOverlay.clamp(0.0, 1.0),
                ),
              ),
            ),
          ),
      ],
    );
  }
}

/// Smooth left/right horizontal slide reel when skipping tracks on circular cover or lyrics.
class _AgileHorizontalCoverReel extends StatefulWidget {
  const _AgileHorizontalCoverReel({
    required this.trackId,
    required this.direction,
    required this.child,
  });

  final int trackId;
  final int direction;
  final Widget child;

  @override
  State<_AgileHorizontalCoverReel> createState() =>
      _AgileHorizontalCoverReelState();
}

class _AgileHorizontalCoverReelState extends State<_AgileHorizontalCoverReel>
    with SingleTickerProviderStateMixin {
  late final AnimationController _ctrl;
  Widget? _outgoing;
  int _activeDir = 1;

  @override
  void initState() {
    super.initState();
    _ctrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 280),
      value: 1.0,
    )..addStatusListener((status) {
        if (status == AnimationStatus.completed && mounted) {
          setState(() => _outgoing = null);
        }
      });
  }

  @override
  void didUpdateWidget(covariant _AgileHorizontalCoverReel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.trackId != widget.trackId) {
      _outgoing = oldWidget.child;
      _activeDir = widget.direction >= 0 ? 1 : -1;
      _ctrl.forward(from: 0.0);
    }
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_outgoing == null || _ctrl.isCompleted) {
      return widget.child;
    }

    return AnimatedBuilder(
      animation: _ctrl,
      builder: (context, _) {
        final t = Curves.easeOutCubic.transform(_ctrl.value.clamp(0.0, 1.0));
        final dir = _activeDir.toDouble();
        return Stack(
          fit: StackFit.passthrough,
          children: [
            FractionalTranslation(
              translation: Offset(-dir * 0.45 * t, 0),
              child: Opacity(
                opacity: (1.0 - t).clamp(0.0, 1.0),
                child: IgnorePointer(child: _outgoing!),
              ),
            ),
            FractionalTranslation(
              translation: Offset(dir * 0.45 * (1.0 - t), 0),
              child: Opacity(opacity: t.clamp(0.0, 1.0), child: widget.child),
            ),
          ],
        );
      },
    );
  }
}

/// Large borderless white Play/Pause icon (NO white circular backdrop — Agile #4).
class _AgileMainPlayButton extends StatefulWidget {
  const _AgileMainPlayButton({
    required this.isPlaying,
    required this.enabled,
    required this.onTap,
  });

  final bool isPlaying;
  final bool enabled;
  final VoidCallback onTap;

  @override
  State<_AgileMainPlayButton> createState() => _AgileMainPlayButtonState();
}

class _AgileMainPlayButtonState extends State<_AgileMainPlayButton> {
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      key: const ValueKey<String>('agile_player_play_btn'),
      behavior: HitTestBehavior.opaque,
      onTapDown: widget.enabled ? (_) => setState(() => _pressed = true) : null,
      onTapUp: widget.enabled ? (_) => setState(() => _pressed = false) : null,
      onTapCancel: () => setState(() => _pressed = false),
      onTap: widget.enabled ? widget.onTap : null,
      child: AnimatedScale(
        scale: _pressed ? 0.85 : 1.0,
        duration: _pressed
            ? const Duration(milliseconds: 85)
            : const Duration(milliseconds: 240),
        curve: _pressed ? Curves.easeOut : AgileUiMotion.springSnap,
        child: SizedBox(
          width: 72,
          height: 72,
          child: Center(
            child: Icon(
              widget.isPlaying ? Icons.pause_rounded : Icons.play_arrow_rounded,
              size: 48,
              color: widget.enabled
                  ? (_pressed
                        ? Colors.white.withValues(alpha: 0.72)
                        : AgileUiColors.text)
                  : AgileUiColors.textSub.withValues(alpha: 0.45),
            ),
          ),
        ),
      ),
    );
  }
}

/// Compact live audio signal path pill rendered directly beneath the progress bar.
class _AgileInlineAudioPipelineBar extends ConsumerWidget {
  const _AgileInlineAudioPipelineBar({required this.onOpenDetail});

  final VoidCallback onOpenDetail;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final track = ref.watch(playbackProvider.select((s) => s.track));
    final isPlaying = ref.watch(playbackProvider.select((s) => s.isPlaying));
    final route = ref.watch(audioOutputRouteProvider);
    final l10n = ref.watch(windChimeL10nProvider);

    final srHz = track?.sampleRateHz ?? 0;
    final String srText;
    if (srHz >= 1000000) {
      srText = '${(srHz / 1000000.0).toStringAsFixed(1)}MHz';
    } else if (srHz > 0) {
      final khz = srHz / 1000.0;
      srText = khz == khz.roundToDouble()
          ? '${khz.round()}kHz'
          : '${khz.toStringAsFixed(1)}kHz';
    } else {
      srText = '--kHz';
    }
    final bitDepth = track?.bitDepth ?? 0;
    final bitText = bitDepth > 0 ? '${bitDepth}bit' : '32bit';
    final rawDev = route.deviceName.trim().isNotEmpty
        ? route.deviceName.trim()
        : l10n.routeSpeaker;
    final devText = rawDev.length > 12 ? '${rawDev.substring(0, 12)}…' : rawDev;

    return AgileSpringPress(
      pressedScale: 0.94,
      child: GestureDetector(
        key: const ValueKey<String>('agile_player_pipeline_bar'),
        behavior: HitTestBehavior.opaque,
        onTap: onOpenDetail,
        onLongPress: onOpenDetail,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                '$srText $bitText',
                style: const TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w500,
                  color: AgileUiColors.textSub,
                  fontFeatures: [FontFeature.tabularFigures()],
                ),
              ),
              const SizedBox(width: 7),
              WindChimeRacingChevrons(
                color: AgileUiColors.textSub,
                animate: isPlaying,
                size: 11,
              ),
              const SizedBox(width: 7),
              Text(
                devText,
                style: const TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w500,
                  color: AgileUiColors.textSub,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Flowing dark ambient glowing backdrop driven by the shell's shared phase
/// (zero phase reset on open/close, zero inner RepaintBoundary offset, pure `srcOver`
/// radial gradients so Impeller never renders rectangular blend seams).
class _AgileAmbientGlowBackdrop extends StatefulWidget {
  const _AgileAmbientGlowBackdrop({
    required this.dominantColors,
    required this.accentColor,
    required this.phaseListenable,
  });

  final List<Color> dominantColors;
  final Color accentColor;
  final ValueListenable<double> phaseListenable;

  @override
  State<_AgileAmbientGlowBackdrop> createState() =>
      _AgileAmbientGlowBackdropState();
}

class _AgileAmbientGlowBackdropState extends State<_AgileAmbientGlowBackdrop>
    with SingleTickerProviderStateMixin {
  late final AnimationController _colorCtrl;

  late Color _fromA;
  late Color _fromB;
  late Color _fromC;
  late Color _toA;
  late Color _toB;
  late Color _toC;

  @override
  void initState() {
    super.initState();
    _colorCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 650),
      value: 1.0,
    );
    final triad = _resolveTriad(widget.dominantColors, widget.accentColor);
    _fromA = _toA = triad.$1;
    _fromB = _toB = triad.$2;
    _fromC = _toC = triad.$3;
  }

  @override
  void didUpdateWidget(covariant _AgileAmbientGlowBackdrop oldWidget) {
    super.didUpdateWidget(oldWidget);
    final nextTriad = _resolveTriad(widget.dominantColors, widget.accentColor);
    if (nextTriad.$1 != _toA ||
        nextTriad.$2 != _toB ||
        nextTriad.$3 != _toC) {
      final t = Curves.easeInOutCubic.transform(_colorCtrl.value);
      _fromA = Color.lerp(_fromA, _toA, t) ?? _toA;
      _fromB = Color.lerp(_fromB, _toB, t) ?? _toB;
      _fromC = Color.lerp(_fromC, _toC, t) ?? _toC;
      _toA = nextTriad.$1;
      _toB = nextTriad.$2;
      _toC = nextTriad.$3;
      _colorCtrl.forward(from: 0.0);
    }
  }

  @override
  void dispose() {
    _colorCtrl.dispose();
    super.dispose();
  }

  (Color, Color, Color) _resolveTriad(List<Color> raw, Color accent) {
    return (
      _lushDarkGlowTone(raw.isNotEmpty ? raw[0] : accent, accent, 0.0),
      _lushDarkGlowTone(raw.length > 1 ? raw[1] : accent, accent, 48.0),
      _lushDarkGlowTone(raw.length > 2 ? raw[2] : accent, accent, -58.0),
    );
  }

  Color _lushDarkGlowTone(Color raw, Color accent, double hueShiftFallback) {
    final hsl = HSLColor.fromColor(raw);
    if (hsl.saturation < 0.14) {
      final base = HSLColor.fromColor(accent);
      return HSLColor.fromAHSL(
        1.0,
        (base.hue + hueShiftFallback) % 360.0,
        base.saturation.clamp(0.45, 0.78),
        0.46,
      ).toColor();
    }
    return hsl
        .withSaturation(hsl.saturation.clamp(0.55, 0.90))
        .withLightness(hsl.lightness.clamp(0.42, 0.58))
        .toColor();
  }

  @override
  Widget build(BuildContext context) {
    final disableAnim = MediaQuery.disableAnimationsOf(context);
    return AnimatedBuilder(
      animation: Listenable.merge([widget.phaseListenable, _colorCtrl]),
      builder: (context, _) {
        final ct = Curves.easeInOutCubic.transform(_colorCtrl.value);
        return CustomPaint(
          size: Size.infinite,
          painter: _AmbientGlowPainter(
            phase: disableAnim ? 0.0 : widget.phaseListenable.value,
            colorA: Color.lerp(_fromA, _toA, ct) ?? _toA,
            colorB: Color.lerp(_fromB, _toB, ct) ?? _toB,
            colorC: Color.lerp(_fromC, _toC, ct) ?? _toC,
          ),
        );
      },
    );
  }
}

class _AmbientGlowPainter extends CustomPainter {
  const _AmbientGlowPainter({
    required this.phase,
    required this.colorA,
    required this.colorB,
    required this.colorC,
  });

  final double phase;
  final Color colorA;
  final Color colorB;
  final Color colorC;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    canvas.drawRect(rect, Paint()..color = const Color(0xFF060609));

    final double theta = phase * math.pi * 2.0;
    final double w = size.width;
    final double h = size.height;

    void drawOrb(Offset center, double radius, Color color, double alpha) {
      final paint = Paint()
        ..shader = RadialGradient(
          colors: [
            color.withValues(alpha: alpha),
            color.withValues(alpha: alpha * 0.54),
            color.withValues(alpha: alpha * 0.16),
            color.withValues(alpha: 0.0),
          ],
          stops: const [0.0, 0.34, 0.70, 1.0],
        ).createShader(Rect.fromCircle(center: center, radius: radius));
      canvas.drawCircle(center, radius, paint);
    }

    drawOrb(
      Offset(
        w * (0.34 + 0.30 * math.cos(theta)),
        h * (0.28 + 0.16 * math.sin(theta * 1.0)),
      ),
      w * 0.92,
      colorA,
      0.56,
    );
    drawOrb(
      Offset(
        w * (0.68 + 0.28 * math.sin(theta + 1.35)),
        h * (0.44 + 0.18 * math.cos(theta - 0.6)),
      ),
      w * 0.86,
      colorB,
      0.46,
    );
    drawOrb(
      Offset(
        w * (0.46 + 0.32 * math.cos(theta - 2.2)),
        h * (0.68 + 0.14 * math.sin(theta + 0.9)),
      ),
      w * 0.84,
      colorC,
      0.40,
    );

    final scrim = Paint()
      ..shader = const LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        stops: [0.0, 0.45, 1.0],
        colors: [
          Color.fromRGBO(0, 0, 0, 0.20),
          Color.fromRGBO(0, 0, 0, 0.10),
          Color.fromRGBO(0, 0, 0, 0.46),
        ],
      ).createShader(rect);
    canvas.drawRect(rect, scrim);
  }

  @override
  bool shouldRepaint(covariant _AmbientGlowPainter oldDelegate) {
    return oldDelegate.phase != phase ||
        oldDelegate.colorA != colorA ||
        oldDelegate.colorB != colorB ||
        oldDelegate.colorC != colorC;
  }
}

/// Isolated 5Hz `3px` white hairline fill + `11×11` knob on scrub, honoring
/// Agile UI's per-theme [ProgressDragMode] (`absolute` / `relative` / `hybrid`).
class _AgileHairlineProgressBar extends ConsumerStatefulWidget {
  const _AgileHairlineProgressBar();

  @override
  ConsumerState<_AgileHairlineProgressBar> createState() =>
      _AgileHairlineProgressBarState();
}

class _AgileHairlineProgressBarState
    extends ConsumerState<_AgileHairlineProgressBar> {
  static const double _moveSlopPx = 6.0;

  int? _activePointer;
  Offset? _downPos;
  double _downDx = 0.0;
  double _dragStartRatio = 0.0;
  bool _movedBeyondSlop = false;
  bool _adjusting = false;
  double? _dragRatio;

  void _resetPointerState() {
    _activePointer = null;
    _downPos = null;
    _movedBeyondSlop = false;
    _adjusting = false;
    _dragRatio = null;
  }

  @override
  Widget build(BuildContext context) {
    final pos = ref.watch(playbackPositionProvider);
    final fallbackDur = ref.watch(playbackProvider.select((s) => s.durationMs));
    final dragMode = ref.watch(
      uiPrefsProvider.select((s) => s.progressDragMode),
    );
    final dur = pos.durationMs > 0 ? pos.durationMs : fallbackDur;

    final liveRatio = dur > 0 ? (pos.positionMs / dur).clamp(0.0, 1.0) : 0.0;
    final ratio = (_adjusting && _dragRatio != null) ? _dragRatio! : liveRatio;
    final shownMs = (_adjusting && _dragRatio != null && dur > 0)
        ? (_dragRatio! * dur).round()
        : pos.positionMs;

    void applyPreview(double nextRatio) {
      if (dur <= 0) return;
      final clamped = nextRatio.clamp(0.0, 1.0);
      setState(() {
        _adjusting = true;
        _dragRatio = clamped;
      });
      ref
          .read(playbackPositionProvider.notifier)
          .setScrubbing(true, previewPositionMs: (clamped * dur).round());
    }

    void commitRatio(double targetRatio) {
      if (dur <= 0) return;
      final clamped = targetRatio.clamp(0.0, 1.0);
      final targetMs = (clamped * dur).round();
      ref.read(playbackPositionProvider.notifier).setScrubbing(false);
      WindChimeHaptics.tap();
      unawaited(ref.read(engineControllerProvider).seekAndSync(targetMs));
    }

    return Row(
      children: [
        SizedBox(
          width: 38,
          child: Text(
            formatDurationMs(shownMs),
            style: const TextStyle(
              fontSize: 11,
              color: AgileUiColors.textSub,
              fontFeatures: [FontFeature.tabularFigures()],
            ),
          ),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: LayoutBuilder(
            builder: (context, constraints) {
              final barW = constraints.maxWidth;
              return Listener(
                key: const ValueKey<String>('agile_player_progress_bar'),
                behavior: HitTestBehavior.opaque,
                onPointerDown: (e) {
                  if (_activePointer != null || dur <= 0 || barW <= 0) return;
                  _activePointer = e.pointer;
                  _downPos = e.position;
                  _downDx = e.localPosition.dx;
                  _dragStartRatio = liveRatio;
                  _movedBeyondSlop = false;
                  if (dragMode == ProgressDragMode.absolute) {
                    WindChimeHaptics.tick();
                    applyPreview(e.localPosition.dx / barW);
                  }
                },
                onPointerMove: (e) {
                  if (_activePointer != e.pointer || dur <= 0 || barW <= 0) {
                    return;
                  }
                  if (!_movedBeyondSlop && _downPos != null) {
                    if ((e.position - _downPos!).distance >= _moveSlopPx) {
                      _movedBeyondSlop = true;
                      if (!_adjusting) {
                        WindChimeHaptics.tick();
                      }
                    }
                  }
                  if (!_movedBeyondSlop) return;
                  final double nextRatio = switch (dragMode) {
                    ProgressDragMode.absolute => e.localPosition.dx / barW,
                    ProgressDragMode.relative || ProgressDragMode.hybrid =>
                      _dragStartRatio + ((e.localPosition.dx - _downDx) / barW),
                  };
                  applyPreview(nextRatio);
                },
                onPointerUp: (e) {
                  if (_activePointer != e.pointer) return;
                  final bool moved = _movedBeyondSlop;
                  final double? draggedRatio = _dragRatio;
                  final double upDx = e.localPosition.dx;
                  setState(_resetPointerState);

                  if (dur <= 0 || barW <= 0) return;
                  if (moved && draggedRatio != null) {
                    commitRatio(draggedRatio);
                    return;
                  }
                  // Stationary tap: commits seek in `absolute` & `hybrid`; ignored in `relative`!
                  if (dragMode == ProgressDragMode.absolute ||
                      dragMode == ProgressDragMode.hybrid) {
                    commitRatio(upDx / barW);
                  } else {
                    ref
                        .read(playbackPositionProvider.notifier)
                        .setScrubbing(false);
                  }
                },
                onPointerCancel: (e) {
                  if (_activePointer != e.pointer) return;
                  final bool wasAdjusting = _adjusting;
                  setState(_resetPointerState);
                  if (wasAdjusting) {
                    ref
                        .read(playbackPositionProvider.notifier)
                        .setScrubbing(false);
                  }
                },
                child: SizedBox(
                  height: 32,
                  child: Stack(
                    alignment: Alignment.centerLeft,
                    clipBehavior: Clip.none,
                    children: [
                      Container(
                        height: 3,
                        width: barW,
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(3),
                          color: Colors.white.withValues(alpha: 0.16),
                        ),
                      ),
                      Container(
                        height: 3,
                        width: barW * ratio,
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(3),
                          color: AgileUiColors.text,
                        ),
                      ),
                      Positioned(
                        left: (barW * ratio - 5.5).clamp(-5.5, barW - 5.5),
                        child: AnimatedOpacity(
                          opacity: _adjusting ? 1.0 : 0.0,
                          duration: const Duration(milliseconds: 140),
                          child: Container(
                            width: 11,
                            height: 11,
                            decoration: const BoxDecoration(
                              shape: BoxShape.circle,
                              color: AgileUiColors.text,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              );
            },
          ),
        ),
        const SizedBox(width: 8),
        SizedBox(
          width: 38,
          child: Text(
            formatDurationMs(dur),
            textAlign: TextAlign.right,
            style: const TextStyle(
              fontSize: 11,
              color: AgileUiColors.textSub,
              fontFeatures: [FontFeature.tabularFigures()],
            ),
          ),
        ),
      ],
    );
  }
}

/// Apple Music-style large bold left-aligned lyrics stage featuring:
/// - Zero 5Hz full-list rebuilds (`playbackPositionProvider.select` by `findActiveLyricIndex`).
/// - Cached row measurement (`O(1)` when track/font/width unchanged).
/// - Top-to-bottom cascading reveal synced to [revealAnimation].
/// - Silky continuous focus wave & depth blur (`ImageFiltered(enabled: ...)` never unmounts!).
/// - GPU-scaled uniform font layout (zero reflow jitter on active line changes or pinch zoom).
/// - Zero-rebuild horizontal swipe track skip via `ValueNotifier<double>`.
class _AgileAppleMusicLyricsPane extends ConsumerStatefulWidget {
  const _AgileAppleMusicLyricsPane({
    super.key,
    required this.revealAnimation,
    this.isReversing = false,
    required this.isPinching,
    required this.pinchScale,
    required this.pinchCommitSeq,
    required this.onExitToDefault,
    required this.onSwitchTrack,
  });

  final Animation<double> revealAnimation;
  final bool isReversing;
  final bool isPinching;
  final ValueListenable<double> pinchScale;
  final int pinchCommitSeq;
  final VoidCallback onExitToDefault;
  final ValueChanged<int> onSwitchTrack;

  @override
  ConsumerState<_AgileAppleMusicLyricsPane> createState() =>
      _AgileAppleMusicLyricsPaneState();
}

class _AgileAppleMusicLyricsPaneState
    extends ConsumerState<_AgileAppleMusicLyricsPane>
    with TickerProviderStateMixin {
  ScrollController? _scrollController;
  double _initialScrollAnchor = 0.0;

  // Shared focus & blur-suppression controllers (replaces per-row implicit controllers!)
  late final AnimationController _focusCtrl;
  late final AnimationController _blurSuppressCtrl;
  late final AnimationController _dragResetCtrl;

  double _focusFrom = -1.0;
  double _focusTo = -1.0;
  int _lastActive = -1;
  int? _lastTrackId;
  double _committedFontSize = 18.0;
  bool _hasInitialScroll = false;
  double _lastRevealRaw = 0.0;

  // Synchronous row-anchor state preserved across pinch commit / font reflow
  int? _pendingAnchorRow;
  double _pendingAnchorFrac = 0.0;
  Timer? _pinchUnblurTimer;

  // Static cross-mount LRU cache so reopening Lyrics Mode does 0 TextPainter.layout()
  // calls on Frame 0 (eliminates 15-22ms UI-thread Frame-0 stall!).
  static final Map<String, List<double>> _sharedRowTopsCache =
      <String, List<double>>{};
  static const int _maxSharedRowCacheEntries = 6;

  // Row measurement cache
  int? _cachedTrackId;
  int _cachedLineCount = -1;
  double _cachedFontSize = -1.0;
  double _cachedWidth = -1.0;
  double _cachedTextScale = -1.0;
  List<double> _cachedRowTops = const <double>[];

  // Zero-rebuild horizontal swipe track skip
  final ValueNotifier<double> _dragDxNotifier = ValueNotifier<double>(0.0);
  double _dragResetStartDx = 0.0;
  int _slideDir = 1;

  // Smooth manual-browse unblur & delayed resume
  bool _userScrolling = false;
  Timer? _unblurTimer;

  double get _currentFocusIdx {
    if (_focusTo < 0) return -1.0;
    if (_focusFrom < 0) return _focusTo;
    final t = AgileUiMotion.lyricsMorphCurve.transform(
      _focusCtrl.value.clamp(0.0, 1.0),
    );
    return lerpDouble(_focusFrom, _focusTo, t) ?? _focusTo;
  }

  @override
  void initState() {
    super.initState();
    _committedFontSize = ref.read(uiPrefsProvider).lyricsFontSize;
    _lastRevealRaw = widget.revealAnimation.value;

    // Seed initial focus immediately so entry NEVER flashes Line 0 -> active line!
    final initLines = ref.read(trackLyricsProvider).data?.lines ?? const <LyricLineDto>[];
    final initPos = ref.read(playbackPositionProvider).positionMs;
    final initActive = findActiveLyricIndex(initLines, initPos + 150);
    if (initActive >= 0) {
      _focusFrom = initActive.toDouble();
      _focusTo = initActive.toDouble();
      _lastActive = initActive;
    }

    _focusCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 420),
      value: 1.0,
    );
    _blurSuppressCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 260),
      reverseDuration: const Duration(milliseconds: 420),
      value: 0.0,
    );
    _dragResetCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 280),
      value: 1.0,
    )..addListener(() {
        final t = AgileUiMotion.springOvershoot.transform(_dragResetCtrl.value);
        _dragDxNotifier.value = _dragResetStartDx * (1.0 - t);
      });

    widget.revealAnimation.addListener(_onRevealTick);
  }

  @override
  void didUpdateWidget(covariant _AgileAppleMusicLyricsPane oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.revealAnimation != widget.revealAnimation) {
      oldWidget.revealAnimation.removeListener(_onRevealTick);
      widget.revealAnimation.addListener(_onRevealTick);
    }
    // Smooth optical blur suppression during two-finger pinch (zero binary pop!)
    if (widget.isPinching && !oldWidget.isPinching) {
      _pinchUnblurTimer?.cancel();
      if (_blurSuppressCtrl.status != AnimationStatus.forward &&
          _blurSuppressCtrl.value < 1.0) {
        unawaited(_blurSuppressCtrl.forward());
      }
    } else if (!widget.isPinching && oldWidget.isPinching) {
      _pinchUnblurTimer?.cancel();
      _pinchUnblurTimer = Timer(const Duration(milliseconds: 350), () {
        if (mounted && !_userScrolling && !widget.isPinching) {
          unawaited(_blurSuppressCtrl.reverse());
        }
      });
    }
  }

  @override
  void dispose() {
    widget.revealAnimation.removeListener(_onRevealTick);
    _unblurTimer?.cancel();
    _pinchUnblurTimer?.cancel();
    _focusCtrl.dispose();
    _blurSuppressCtrl.dispose();
    _dragResetCtrl.dispose();
    _dragDxNotifier.dispose();
    _scrollController?.dispose();
    super.dispose();
  }

  void _captureFontChangeAnchor() {
    final sc = _scrollController;
    if (sc == null || !sc.hasClients || _cachedRowTops.length <= 1) {
      _pendingAnchorRow = null;
      return;
    }
    final viewport = sc.position.viewportDimension;
    final contentY = sc.offset + viewport * 0.36;
    int anchorIdx = 0;
    for (int i = 0; i < _cachedRowTops.length - 1; i++) {
      if (_cachedRowTops[i + 1] > contentY) {
        anchorIdx = i;
        break;
      }
      anchorIdx = i;
    }
    final rowTop = _cachedRowTops[anchorIdx];
    final rowH = math.max(1.0, _cachedRowTops[anchorIdx + 1] - rowTop);
    _pendingAnchorRow = anchorIdx;
    _pendingAnchorFrac = ((contentY - rowTop) / rowH).clamp(0.0, 1.0);
  }

  void _onRevealTick() {
    final now = widget.revealAnimation.value;
    if (_lastRevealRaw <= 0.001 && now > 0.001) {
      // Snap scroll immediately before the cascade reveal begins so zero jump occurs mid-flight.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _lastActive >= 0) {
          _scrollToActiveLine(_lastActive, animate: false);
        }
      });
    }
    _lastRevealRaw = now;
  }

  void _onUserScrollStart() {
    _unblurTimer?.cancel();
    if (!_userScrolling) {
      _userScrolling = true;
    }
    if (_blurSuppressCtrl.status != AnimationStatus.forward &&
        _blurSuppressCtrl.value < 1.0) {
      unawaited(_blurSuppressCtrl.forward());
    }
  }

  void _scheduleUserScrollResume() {
    _unblurTimer?.cancel();
    _unblurTimer = Timer(const Duration(milliseconds: 2000), () {
      if (!mounted) return;
      _userScrolling = false;
      if (!widget.isPinching) {
        unawaited(_blurSuppressCtrl.reverse());
      }
      if (_lastActive >= 0) {
        _scrollToActiveLine(_lastActive, animate: true);
      }
    });
  }

  void _scrollToActiveLine(int activeIdx, {required bool animate}) {
    final sc = _scrollController;
    if (activeIdx < 0 ||
        sc == null ||
        !sc.hasClients ||
        activeIdx + 1 >= _cachedRowTops.length) {
      return;
    }
    final viewport = sc.position.viewportDimension;
    final maxScroll = sc.position.maxScrollExtent;
    final rowMid =
        (_cachedRowTops[activeIdx] + _cachedRowTops[activeIdx + 1]) * 0.5;
    final target = (rowMid - viewport * 0.34).clamp(0.0, maxScroll);
    final double speed = ref
        .read(uiPrefsProvider)
        .lyricsAnimSpeed
        .clamp(
          UiPrefsState.minLyricsAnimSpeed,
          UiPrefsState.maxLyricsAnimSpeed,
        );
    _focusCtrl.duration = Duration(
      milliseconds: (420.0 / speed).round().clamp(160, 900),
    );
    if (!animate) {
      sc.jumpTo(target);
    } else {
      unawaited(
        sc.animateTo(
          target,
          duration: Duration(
            milliseconds: (520.0 / speed).round().clamp(200, 1100),
          ),
          curve: AgileUiMotion.lyricsMorphCurve,
        ),
      );
    }
  }

  List<double> _getOrMeasureRowTops({
    required int? trackId,
    required List<LyricLineDto> lines,
    required double maxWidth,
    required double baseFontSize,
    required TextScaler textScaler,
    required TextDirection textDirection,
    required TextStyle baseStyle,
  }) {
    final scaleFactor = textScaler.scale(1.0);
    if (_cachedTrackId == trackId &&
        _cachedLineCount == lines.length &&
        (_cachedFontSize - baseFontSize).abs() < 0.05 &&
        (_cachedWidth - maxWidth).abs() < 0.5 &&
        (_cachedTextScale - scaleFactor).abs() < 0.01 &&
        _cachedRowTops.length == lines.length + 1) {
      return _cachedRowTops;
    }

    final String sharedKey =
        '${trackId ?? -1}|${lines.length}|${baseFontSize.toStringAsFixed(1)}|'
        '${maxWidth.round()}|${scaleFactor.toStringAsFixed(2)}';
    final List<double>? cachedShared = _sharedRowTopsCache[sharedKey];
    if (cachedShared != null && cachedShared.length == lines.length + 1) {
      _cachedTrackId = trackId;
      _cachedLineCount = lines.length;
      _cachedFontSize = baseFontSize;
      _cachedWidth = maxWidth;
      _cachedTextScale = scaleFactor;
      _cachedRowTops = cachedShared;
      return cachedShared;
    }

    final tops = List<double>.filled(lines.length + 1, 0.0);
    // Match ListView padding: left 42px, right 58px (leaves room for volume bar & 1.075x scale)
    final usableW = math.max(80.0, maxWidth - 100.0);
    double cursor = 72.0;
    for (int i = 0; i < lines.length; i++) {
      tops[i] = cursor;
      final line = lines[i];
      final mainPainter = TextPainter(
        text: TextSpan(
          text: line.text,
          style: baseStyle.copyWith(
            fontSize: baseFontSize,
            fontWeight: FontWeight.w700,
            height: 1.24,
            letterSpacing: -0.2,
          ),
        ),
        textAlign: TextAlign.left,
        textDirection: textDirection,
        textScaler: textScaler,
      )..layout(maxWidth: usableW);
      double rowH = mainPainter.height + 24.0;
      if (line.translation != null && line.translation!.trim().isNotEmpty) {
        final trPainter = TextPainter(
          text: TextSpan(
            text: line.translation!.trim(),
            style: baseStyle.copyWith(
              fontSize: math.max(12.0, baseFontSize * 0.64),
              height: 1.3,
              fontWeight: FontWeight.w600,
            ),
          ),
          textAlign: TextAlign.left,
          textDirection: textDirection,
          textScaler: textScaler,
        )..layout(maxWidth: usableW);
        rowH += 5.0 + trPainter.height;
      }
      cursor += rowH;
    }
    tops[lines.length] = cursor;

    _cachedTrackId = trackId;
    _cachedLineCount = lines.length;
    _cachedFontSize = baseFontSize;
    _cachedWidth = maxWidth;
    _cachedTextScale = scaleFactor;
    _cachedRowTops = tops;
    if (_sharedRowTopsCache.length >= _maxSharedRowCacheEntries) {
      _sharedRowTopsCache.remove(_sharedRowTopsCache.keys.first);
    }
    _sharedRowTopsCache[sharedKey] = tops;
    return tops;
  }

  int _findFirstVisibleIndex(List<double> tops) {
    if (tops.length <= 1) return 0;
    final sc = _scrollController;
    final offset = (sc != null && sc.hasClients)
        ? sc.offset
        : _initialScrollAnchor;
    for (int i = 0; i < tops.length - 1; i++) {
      if (tops[i + 1] > offset + 24.0) return i;
    }
    return math.max(0, tops.length - 2);
  }

  Widget _wrapHorizontalSwipe(Widget child, int trackId) {
    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      onHorizontalDragStart: (_) {
        if (widget.isPinching) return;
        _dragResetCtrl.stop();
      },
      onHorizontalDragUpdate: (d) {
        if (widget.isPinching) return;
        _dragDxNotifier.value =
            (_dragDxNotifier.value + d.delta.dx).clamp(-120.0, 120.0);
      },
      onHorizontalDragEnd: (d) {
        if (widget.isPinching) {
          _dragDxNotifier.value = 0.0;
          return;
        }
        final dx = _dragDxNotifier.value;
        final vx = d.primaryVelocity ?? 0.0;
        if (dx <= -56.0 || (dx <= -26.0 && vx <= -340.0)) {
          WindChimeHaptics.impact();
          _dragDxNotifier.value = 0.0;
          setState(() => _slideDir = 1);
          widget.onSwitchTrack(1);
          ref.read(playbackProvider.notifier).hintTrackSwitchDirection(1);
          unawaited(rust_pb.nextTrack());
        } else if (dx >= 56.0 || (dx >= 26.0 && vx >= 340.0)) {
          WindChimeHaptics.impact();
          _dragDxNotifier.value = 0.0;
          setState(() => _slideDir = -1);
          widget.onSwitchTrack(-1);
          ref.read(playbackProvider.notifier).hintTrackSwitchDirection(-1);
          unawaited(rust_pb.prevTrack());
        } else {
          _dragResetStartDx = dx;
          _dragResetCtrl.forward(from: 0.0);
        }
      },
      onHorizontalDragCancel: () {
        _dragResetStartDx = _dragDxNotifier.value;
        _dragResetCtrl.forward(from: 0.0);
      },
      child: ValueListenableBuilder<double>(
        valueListenable: _dragDxNotifier,
        builder: (context, dx, c) {
          return Transform.translate(offset: Offset(dx, 0.0), child: c);
        },
        child: _AgileHorizontalCoverReel(
          trackId: trackId,
          direction: _slideDir,
          child: child,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final lyricsState = ref.watch(trackLyricsProvider);
    final data = lyricsState.data;
    final lines = data?.lines ?? const <LyricLineDto>[];

    // Zero 5Hz rebuilds: rebuilds ONLY when the active lyric index actually changes!
    final int activeIdx = ref.watch(
      playbackPositionProvider.select(
        (s) => findActiveLyricIndex(lines, s.positionMs + 150),
      ),
    );
    final currentTrackId = ref.watch(
      playbackProvider.select((s) => s.track?.id ?? 0),
    );
    final externalFontSize = ref.watch(
      uiPrefsProvider.select((s) => s.lyricsFontSize),
    );
    final l10n = ref.watch(windChimeL10nProvider);

    // Commit font size synchronously with exact row anchoring (ZERO 1-2 frame jump!)
    if (!widget.isPinching &&
        (externalFontSize - _committedFontSize).abs() > 0.05) {
      _captureFontChangeAnchor();
      _committedFontSize = externalFontSize.clamp(
        UiPrefsState.minLyricsFontSize,
        UiPrefsState.maxLyricsFontSize,
      );
      _cachedLineCount = -1;
    }

    // Smoothly animate continuous focus index when active line changes
    if (activeIdx != _focusTo.round()) {
      final prev = _currentFocusIdx;
      _focusFrom = prev < 0 ? activeIdx.toDouble() : prev;
      _focusTo = activeIdx.toDouble();
      if (_focusTo >= 0) {
        if (!_hasInitialScroll) {
          _focusFrom = _focusTo;
          _focusCtrl.value = 1.0;
        } else {
          _focusCtrl.forward(from: 0.0);
        }
      }
    }

    final double baseFontSize = agileLyricsFontPx(_committedFontSize);

    if (!lyricsState.hasLyrics) {
      return _wrapHorizontalSwipe(
        AnimatedBuilder(
          key: ValueKey<String>('agile_lyrics_empty_$currentTrackId'),
          animation: widget.revealAnimation,
          builder: (context, child) {
            final raw = widget.revealAnimation.value.clamp(0.0, 1.0);
            final bool rev =
                widget.isReversing ||
                widget.revealAnimation.status == AnimationStatus.reverse;
            final double op = rev
                ? Curves.easeIn.transform(raw)
                : Curves.easeOut.transform(((raw - 0.14) / 0.62).clamp(0.0, 1.0));
            final double dy = rev
                ? -18.0 * (1.0 - op)
                : -24.0 * (1.0 - AgileUiMotion.lyricsCascadeCurve.transform(op));
            return Opacity(
              opacity: op,
              child: Transform.translate(offset: Offset(0, dy), child: child),
            );
          },
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () {
              if (widget.isPinching) return;
              WindChimeHaptics.tap();
              widget.onExitToDefault();
            },
            child: Center(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 48),
                child: Text(
                  l10n.lyricsEmptyPlaceholder,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: baseFontSize.clamp(16.0, 26.0),
                    fontWeight: FontWeight.w600,
                    color: Colors.white.withValues(alpha: 0.60),
                  ),
                ),
              ),
            ),
          ),
        ),
        currentTrackId,
      );
    }

    return _wrapHorizontalSwipe(
      LayoutBuilder(
        key: ValueKey<String>('agile_lyrics_list_$currentTrackId'),
        builder: (context, constraints) {
          final h = constraints.maxHeight;
          final topFadeStop = h > 0 ? (68.0 / h).clamp(0.05, 0.22) : 0.14;
          final botFadeStop = h > 0 ? (78.0 / h).clamp(0.06, 0.25) : 0.16;

          final rowTops = _getOrMeasureRowTops(
            trackId: data?.trackId,
            lines: lines,
            maxWidth: constraints.maxWidth,
            baseFontSize: baseFontSize,
            textScaler: MediaQuery.textScalerOf(context),
            textDirection: Directionality.of(context),
            baseStyle: DefaultTextStyle.of(context).style,
          );

          // Lazy-initialize ScrollController right at the active line offset so
          // Frame 1 NEVER flashes Line 0 before jumping down!
          if (_scrollController == null) {
            final maxEst = math.max(0.0, rowTops.last + 120.0 - h);
            double initOffset = 0.0;
            if (activeIdx >= 0 && activeIdx + 1 < rowTops.length) {
              final rowMid = (rowTops[activeIdx] + rowTops[activeIdx + 1]) * 0.5;
              initOffset = (rowMid - h * 0.34).clamp(0.0, maxEst);
            }
            _initialScrollAnchor = initOffset;
            _scrollController = ScrollController(initialScrollOffset: initOffset);
            _hasInitialScroll = true;
            _lastTrackId = data?.trackId;
            _lastActive = activeIdx;
          } else {
            // Apply synchronous row-anchored offset immediately on font commit
            if (_pendingAnchorRow != null &&
                _scrollController!.hasClients &&
                _scrollController!.position.hasContentDimensions) {
              final int maxAnchor = math.max<int>(0, rowTops.length - 2);
              final int anchorIdx = _pendingAnchorRow!.clamp(0, maxAnchor);
              final frac = _pendingAnchorFrac;
              _pendingAnchorRow = null;
              final newTop = rowTops[anchorIdx];
              final newH = math.max(1.0, rowTops[anchorIdx + 1] - newTop);
              final maxEst = math.max(0.0, rowTops.last + 120.0 - h);
              final target = (newTop + frac * newH - h * 0.36).clamp(
                0.0,
                maxEst,
              );
              _scrollController!.position.correctPixels(target);
              _initialScrollAnchor = target;
            }

            final trackChanged = _lastTrackId != data?.trackId;
            final idxChanged = activeIdx != _lastActive;
            if (activeIdx >= 0 &&
                (trackChanged || (idxChanged && !_userScrolling))) {
              final jumpNow = trackChanged;
              _lastTrackId = data?.trackId;
              _lastActive = activeIdx;
              WidgetsBinding.instance.addPostFrameCallback((_) {
                if (!mounted ||
                    _scrollController == null ||
                    !_scrollController!.hasClients) {
                  return;
                }
                _scrollToActiveLine(activeIdx, animate: !jumpNow);
              });
            } else if (trackChanged) {
              _lastTrackId = data?.trackId;
              _lastActive = activeIdx;
            }
          }

          return ShaderMask(
            blendMode: BlendMode.dstIn,
            shaderCallback: (bounds) => LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              stops: [0.0, topFadeStop, 1.0 - botFadeStop, 1.0],
              colors: const [
                Colors.transparent,
                Colors.white,
                Colors.white,
                Colors.transparent,
              ],
            ).createShader(bounds),
            child: NotificationListener<ScrollNotification>(
              onNotification: (n) {
                if (n is ScrollStartNotification && n.dragDetails != null) {
                  _onUserScrollStart();
                } else if (n is ScrollUpdateNotification &&
                    n.dragDetails != null) {
                  _onUserScrollStart();
                } else if (n is ScrollEndNotification && _userScrolling) {
                  _scheduleUserScrollResume();
                }
                return false;
              },
              child: ValueListenableBuilder<double>(
                valueListenable: widget.pinchScale,
                builder: (context, pScale, listChild) {
                  return Transform.scale(
                    scale: widget.isPinching ? pScale : 1.0,
                    alignment: const Alignment(-0.82, -0.20),
                    child: listChild,
                  );
                },
                child: ListView.builder(
                  controller: _scrollController!,
                  physics: widget.isPinching
                      ? const NeverScrollableScrollPhysics()
                      : const BouncingScrollPhysics(
                          parent: AlwaysScrollableScrollPhysics(),
                        ),
                  padding: const EdgeInsets.only(top: 72, bottom: 120),
                  itemCount: lines.length,
                  itemBuilder: (context, index) {
                    final line = lines[index];
                    final ms = line.timeMs?.toInt();
                    final hasTrans =
                        line.translation != null &&
                        line.translation!.trim().isNotEmpty;

                    return GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: widget.isPinching
                          ? null
                          : (ms == null
                                ? () {
                                    WindChimeHaptics.tap();
                                    widget.onExitToDefault();
                                  }
                                : () {
                                    WindChimeHaptics.tap();
                                    _unblurTimer?.cancel();
                                    _userScrolling = false;
                                    unawaited(_blurSuppressCtrl.reverse());
                                    _scrollToActiveLine(index, animate: true);
                                    unawaited(
                                      ref
                                          .read(engineControllerProvider)
                                          .seekAndSync(ms),
                                    );
                                  }),
                      child: AnimatedBuilder(
                        animation: Listenable.merge([
                          _focusCtrl,
                          _blurSuppressCtrl,
                          widget.revealAnimation,
                        ]),
                        builder: (context, _) {
                          final double revealRaw = widget.revealAnimation.value
                              .clamp(0.0, 1.0);
                          final bool revealReversing =
                              widget.isReversing ||
                              widget.revealAnimation.status ==
                                  AnimationStatus.reverse;

                          // Top-to-bottom cascading reveal per visible row!
                          double cascadeOp = 1.0;
                          double cascadeDy = 0.0;
                          if (revealRaw < 0.999) {
                            if (revealReversing) {
                              cascadeOp = Curves.easeIn.transform(
                                ((revealRaw - 0.18) / 0.82).clamp(0.0, 1.0),
                              );
                              cascadeDy = -18.0 * (1.0 - cascadeOp);
                            } else {
                              final firstVis = _findFirstVisibleIndex(rowTops);
                              final rank = (index - firstVis).clamp(0, 8);
                              final start = 0.14 + rank * 0.055;
                              final end = (start + 0.42).clamp(0.0, 1.0);
                              final localT =
                                  ((revealRaw - start) /
                                          math.max(0.01, end - start))
                                      .clamp(0.0, 1.0);
                              final posT = AgileUiMotion.lyricsCascadeCurve
                                  .transform(localT);
                              cascadeOp = Curves.easeOut.transform(
                                (localT / 0.68).clamp(0.0, 1.0),
                              );
                              cascadeDy = -28.0 * (1.0 - posT);
                            }
                          }

                          final double focusIdx = _currentFocusIdx;
                          final double d = activeIdx >= 0
                              ? (index - focusIdx).abs()
                              : 0.0;
                          final double emphasis = activeIdx >= 0
                              ? (1.0 - d).clamp(0.0, 1.0)
                              : 0.0;
                          final double suppress = Curves.easeOutCubic.transform(
                            _blurSuppressCtrl.value,
                          );

                          // Continuous silky blur (smoothly ramps in after reveal, never pops!)
                          final double rawSigma =
                              ((d - 0.55).clamp(0.0, 4.0) * 0.65).clamp(
                                0.0,
                                2.35,
                              );
                          final double revealBlurRamp =
                              ((revealRaw - 0.72) / 0.28).clamp(0.0, 1.0);
                          final double sigma =
                              rawSigma * (1.0 - suppress) * revealBlurRamp;

                          final double baseInactiveOp =
                              (0.46 - math.min(d, 4.0) * 0.055).clamp(
                                0.22,
                                0.46,
                              );
                          final double browsedOp =
                              lerpDouble(baseInactiveOp, 0.78, suppress) ??
                              baseInactiveOp;
                          final double finalOp =
                              (lerpDouble(browsedOp, 1.0, emphasis) ??
                                      browsedOp) *
                              cascadeOp;

                          final double rowScale = 1.0 + 0.075 * emphasis;
                          final double rowLift = -1.5 * emphasis + cascadeDy;

                          return Transform.translate(
                            offset: Offset(0, rowLift),
                            child: Transform.scale(
                              scale: rowScale,
                              alignment: Alignment.centerLeft,
                              child: ImageFiltered(
                                enabled: sigma > 0.03,
                                imageFilter: ImageFilter.blur(
                                  sigmaX: sigma,
                                  sigmaY: sigma,
                                ),
                                child: Padding(
                                  padding: const EdgeInsets.fromLTRB(
                                    42,
                                    12,
                                    58,
                                    12,
                                  ),
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        line.text,
                                        textAlign: TextAlign.left,
                                        style: TextStyle(
                                          fontSize: baseFontSize,
                                          height: 1.24,
                                          fontWeight: FontWeight.w700,
                                          letterSpacing: -0.2,
                                          color: Colors.white.withValues(
                                            alpha: finalOp.clamp(0.0, 1.0),
                                          ),
                                          shadows: emphasis > 0.05
                                              ? [
                                                  Shadow(
                                                    color: Colors.white
                                                        .withValues(
                                                          alpha:
                                                              0.26 *
                                                              emphasis *
                                                              cascadeOp,
                                                        ),
                                                    blurRadius: 16,
                                                  ),
                                                ]
                                              : null,
                                        ),
                                      ),
                                      if (hasTrans)
                                        Padding(
                                          padding: const EdgeInsets.only(
                                            top: 5,
                                          ),
                                          child: Text(
                                            line.translation!.trim(),
                                            textAlign: TextAlign.left,
                                            style: TextStyle(
                                              fontSize: math.max(
                                                12.0,
                                                baseFontSize * 0.64,
                                              ),
                                              height: 1.3,
                                              fontWeight: FontWeight.w600,
                                              color: Colors.white.withValues(
                                                alpha:
                                                    ((lerpDouble(
                                                                browsedOp *
                                                                    0.80,
                                                                0.76,
                                                                emphasis,
                                                              ) ??
                                                              0.4) *
                                                            cascadeOp)
                                                        .clamp(0.0, 1.0),
                                              ),
                                            ),
                                          ),
                                        ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          );
                        },
                      ),
                    );
                  },
                ),
              ),
            ),
          );
        },
      ),
      currentTrackId,
    );
  }
}

/// Exact `angle_ui` `#timer_sheet`: 4-preset grid + custom H/M steppers + accent pill switch.
class _AgileSleepTimerSheet extends ConsumerStatefulWidget {
  const _AgileSleepTimerSheet();

  @override
  ConsumerState<_AgileSleepTimerSheet> createState() =>
      _AgileSleepTimerSheetState();
}

class _AgileSleepTimerSheetState extends ConsumerState<_AgileSleepTimerSheet> {
  static const List<int> _presets = [15, 30, 60, 90];
  int _hours = 0;
  int _minutes = 30;
  bool _waitEnd = false;

  @override
  void initState() {
    super.initState();
    final timer = ref.read(sleepTimerProvider);
    final prefs = ref.read(uiPrefsProvider);
    if (timer.active && timer.remainingSec > 0) {
      _hours = timer.remainingSec ~/ 3600;
      _minutes = (timer.remainingSec % 3600) ~/ 60;
    }
    _waitEnd = prefs.sleepStopAfterCurrent;
  }

  @override
  Widget build(BuildContext context) {
    final l10n = ref.watch(windChimeL10nProvider);
    final accent = Theme.of(context).colorScheme.primary;
    final totalMin = _hours * 60 + _minutes;

    Widget stepper(
      int value,
      String unit,
      VoidCallback onMinus,
      VoidCallback onPlus,
    ) {
      return Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          _circleStep('−', onMinus),
          const SizedBox(width: 8),
          SizedBox(
            width: 30,
            child: Text(
              '$value',
              textAlign: TextAlign.center,
              style: const TextStyle(
                fontSize: 20,
                fontWeight: FontWeight.w600,
                color: AgileUiColors.text,
                fontFeatures: [FontFeature.tabularFigures()],
              ),
            ),
          ),
          const SizedBox(width: 8),
          _circleStep('+', onPlus),
          const SizedBox(width: 6),
          Text(
            unit,
            style: const TextStyle(fontSize: 12, color: AgileUiColors.textSub),
          ),
        ],
      );
    }

    return SafeArea(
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
                    l10n.sleepTimer,
                    style: const TextStyle(
                      fontSize: 17,
                      fontWeight: FontWeight.w600,
                      color: AgileUiColors.text,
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
            const SizedBox(height: 10),
            Row(
              children: [
                for (int i = 0; i < _presets.length; i++) ...[
                  if (i > 0) const SizedBox(width: 8),
                  Expanded(
                    child: GestureDetector(
                      onTap: () {
                        WindChimeHaptics.tap();
                        setState(() {
                          _hours = _presets[i] ~/ 60;
                          _minutes = _presets[i] % 60;
                        });
                      },
                      child: Container(
                        height: 40,
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(10),
                          color: totalMin == _presets[i]
                              ? AgileUiColors.text
                              : AgileUiColors.surface,
                        ),
                        alignment: Alignment.center,
                        child: Text(
                          '${_presets[i]} ${l10n.isEn ? "m" : "分钟"}',
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: totalMin == _presets[i]
                                ? FontWeight.w600
                                : FontWeight.w500,
                            color: totalMin == _presets[i]
                                ? const Color(0xFF000000)
                                : AgileUiColors.textSub,
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ],
            ),
            const SizedBox(height: 18),
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                stepper(
                  _hours,
                  l10n.isEn ? 'h' : '时',
                  () => setState(() => _hours = (_hours + 23) % 24),
                  () => setState(() => _hours = (_hours + 1) % 24),
                ),
                const SizedBox(width: 24),
                stepper(
                  _minutes,
                  l10n.isEn ? 'm' : '分',
                  () => setState(() => _minutes = (_minutes + 59) % 60),
                  () => setState(() => _minutes = (_minutes + 1) % 60),
                ),
              ],
            ),
            const SizedBox(height: 16),
            GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () {
                WindChimeHaptics.tap();
                setState(() => _waitEnd = !_waitEnd);
              },
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        l10n.stopAfterCurrentTrack,
                        style: const TextStyle(
                          fontSize: 14,
                          color: AgileUiColors.text,
                        ),
                      ),
                    ),
                    AnimatedContainer(
                      duration: const Duration(milliseconds: 180),
                      width: 46,
                      height: 27,
                      padding: const EdgeInsets.all(3),
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(999),
                        color: _waitEnd
                            ? accent
                            : Colors.white.withValues(alpha: 0.18),
                      ),
                      child: AnimatedAlign(
                        duration: const Duration(milliseconds: 180),
                        alignment: _waitEnd
                            ? Alignment.centerRight
                            : Alignment.centerLeft,
                        child: Container(
                          width: 21,
                          height: 21,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: _waitEnd
                                ? const Color(0xFF000000)
                                : AgileUiColors.text,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 10),
            _sheetBtn(
              label: l10n.startTimer,
              primary: true,
              onTap: () {
                if (totalMin <= 0) {
                  ref
                      .read(toastProvider.notifier)
                      .show(l10n.selectPositiveDuration);
                  return;
                }
                WindChimeHaptics.tap();
                unawaited(
                  ref
                      .read(uiPrefsProvider.notifier)
                      .setSleepStopAfterCurrent(_waitEnd),
                );
                unawaited(
                  rust_pb.setSleepTimer(
                    durationSec: totalMin * 60,
                    stopAfterCurrent: _waitEnd,
                  ),
                );
                Navigator.of(context).pop();
              },
            ),
            const SizedBox(height: 10),
            _sheetBtn(
              label: l10n.cancelTimer,
              primary: false,
              onTap: () {
                WindChimeHaptics.tap();
                unawaited(rust_pb.cancelSleepTimer());
                Navigator.of(context).pop();
              },
            ),
          ],
        ),
      ),
    );
  }

  Widget _circleStep(String symbol, VoidCallback onTap) {
    return GestureDetector(
      onTap: () {
        WindChimeHaptics.tick();
        onTap();
      },
      child: Container(
        width: 36,
        height: 36,
        decoration: const BoxDecoration(
          shape: BoxShape.circle,
          color: AgileUiColors.surface,
        ),
        alignment: Alignment.center,
        child: Text(
          symbol,
          style: const TextStyle(
            fontSize: 18,
            fontWeight: FontWeight.w500,
            color: AgileUiColors.text,
          ),
        ),
      ),
    );
  }

  Widget _sheetBtn({
    required String label,
    required bool primary,
    required VoidCallback onTap,
  }) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        height: 48,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(14),
          color: primary ? AgileUiColors.text : AgileUiColors.surface,
        ),
        alignment: Alignment.center,
        child: Text(
          label,
          style: TextStyle(
            fontSize: 15,
            fontWeight: FontWeight.w600,
            color: primary ? const Color(0xFF000000) : AgileUiColors.text,
          ),
        ),
      ),
    );
  }
}

class _AgileAudioPipelineSheet extends ConsumerWidget {
  const _AgileAudioPipelineSheet();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final track = ref.watch(playbackProvider.select((s) => s.track));
    final diag = ref.watch(
      engineBootstrapProvider.select((s) => s.diagnostics),
    );
    final route = ref.watch(audioOutputRouteProvider);
    final l10n = ref.watch(windChimeL10nProvider);

    final srHz = track?.sampleRateHz ?? 0;
    final srLabel = srHz > 0
        ? '${(srHz / 1000.0).toStringAsFixed(srHz % 1000 == 0 ? 0 : 1)}kHz'
        : '--';
    final audioInfo = track != null
        ? '${(track.codec.isNotEmpty ? track.codec : track.format.name).toUpperCase()} · $srLabel · ${track.bitDepth}bit · ${track.channels}ch'
        : l10n.unknownTrack;
    final resampling = diag?.resamplingActive ?? false;
    final trackInfo =
        '32bit DSP · ${resampling ? l10n.pipelineResampleActive : l10n.pipelineResampleBypass}';
    final backend = switch (diag?.activeBackend) {
      AudioBackendKindDto.openSlEs => 'OpenSL ES',
      AudioBackendKindDto.audioTrack => 'AudioTrack',
      AudioBackendKindDto.cpalDesktop => 'Desktop',
      _ => 'AAudio',
    };
    final outSr = diag?.actualOutputSampleRateHz ?? 0;
    final outSrText = outSr > 0
        ? '${(outSr / 1000.0).toStringAsFixed(outSr % 1000 == 0 ? 0 : 1)} kHz'
        : '--';
    final outputInfo =
        '$backend · $outSrText · XRuns: ${diag?.xrunCount ?? BigInt.zero}';
    final routeKind = switch (route.kind) {
      AudioOutputRouteKind.wired => l10n.routeWired,
      AudioOutputRouteKind.bluetooth =>
        route.bluetoothCodec.isNotEmpty
            ? '${l10n.routeBluetooth} (${route.bluetoothCodec})'
            : l10n.routeBluetooth,
      AudioOutputRouteKind.usbSystem ||
      AudioOutputRouteKind.usbExclusiveReserved => l10n.routeUsbSystem,
      AudioOutputRouteKind.speaker => l10n.routeSpeaker,
    };
    final hwInfo = '$routeKind · ${route.deviceName}';

    Widget row(String k, String v) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(
              width: 78,
              child: Text(
                k,
                style: const TextStyle(
                  fontSize: 13,
                  color: AgileUiColors.textSub,
                ),
              ),
            ),
            Expanded(
              child: Text(
                v,
                textAlign: TextAlign.right,
                style: const TextStyle(
                  fontSize: 13,
                  color: AgileUiColors.text,
                ),
              ),
            ),
          ],
        ),
      );
    }

    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 14, 20, 22),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    l10n.pipelineTitle,
                    style: const TextStyle(
                      fontSize: 17,
                      fontWeight: FontWeight.w600,
                      color: AgileUiColors.text,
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
            const Divider(color: AgileUiColors.line),
            row(l10n.pipelineStageAudio, audioInfo),
            row(l10n.pipelineStageTrack, trackInfo),
            row(l10n.pipelineStageOutput, outputInfo),
            row(l10n.pipelineStageHardware, hwInfo),
          ],
        ),
      ),
    );
  }
}
