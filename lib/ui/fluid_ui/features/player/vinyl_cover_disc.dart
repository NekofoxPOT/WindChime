import 'dart:math' as math;

import 'package:flutter/scheduler.dart';
import 'package:material_ui/material_ui.dart';
import 'package:windchime/ui/fluid_ui/theme/windchime_glass_theme.dart';
import 'package:windchime/ui/fluid_ui/theme/windchime_motion.dart';
import 'package:windchime/ui/fluid_ui/widgets/ambient_cover_backdrop.dart';

/// 120fps Zero-Rebuild WindChime Vinyl Album Disc implementing exact `glass_ui` physics:
///
/// - Uses `ValueNotifier<double>` + `RepaintBoundary` + cached `child` so continuous
///   rotation is a pure GPU matrix transform (0 widget rebuilds per frame!).
/// - Playing: morphs smoothly into 100% circle (`300ms ease`) and rotates at `22.5°/s`.
/// - Paused: computes nearest `360°` upright angle, decelerates cleanly (`Curves.fastOutSlowIn`,
///   `<= 1.0s`), and ONLY after reaching `0° mod 360°` morphs corners back to `restingRadiusFraction`.
/// - Track switch while playing (`trackKey` changes): **短暂回正特性** — stays 100% circular
///   (never squares!), smoothly snaps upright to nearest `360°` (`<= 1.0s`), then seamlessly
///   resumes spinning from upright!
/// - `active`: when `false` (e.g. hidden Mini-bar vinyl on Page 1), pauses the `Ticker` so
///   zero background vsync frames are wasted.
class WindChimeVinylDisc extends StatefulWidget {
  const WindChimeVinylDisc({
    super.key,
    required this.coverPath,
    required this.size,
    required this.isPlaying,
    this.trackKey,
    this.active = true,
    this.restingRadiusFraction = 0.05,
    this.showShadow = true,
    this.initialAngleDeg = 0.0,
    this.initialCircular = false,
    this.holdShapeOnPause = false,
    this.snapOnTrackChange = true,
    this.angleSpy,
  });

  final String? coverPath;
  final double size;
  final bool isPlaying;

  /// Identifier of the current track (e.g. `track.id`). Changing this while `isPlaying`
  /// triggers the signature circular brief upright snap-back (`切歌短暂回正特性`) when
  /// [snapOnTrackChange] is true.
  final Object? trackKey;

  /// Set `false` when hidden off-screen so the rotation Ticker stops consuming frames.
  final bool active;
  final double restingRadiusFraction;
  final bool showShadow;

  /// Starting angle in degrees when mounted (used to freeze outgoing vinyl orientation
  /// seamlessly across horizontal disc-slide track transitions).
  final double initialAngleDeg;

  /// Whether the disc starts in its 100% circular vinyl state even when [isPlaying] is false.
  final bool initialCircular;

  /// Keeps the current circular/square shape frozen when [isPlaying] is false (outgoing slide).
  final bool holdShapeOnPause;

  /// Set `false` when the parent runs a sleeve-slide transition so incoming discs start cleanly
  /// upright at `0°` without a mid-slide snap-back hitch.
  final bool snapOnTrackChange;

  /// Optional lightweight spy updated every frame with the live rotation angle in degrees.
  final ValueNotifier<double>? angleSpy;

  @override
  State<WindChimeVinylDisc> createState() => _WindChimeVinylDiscState();
}

class _WindChimeVinylDiscState extends State<WindChimeVinylDisc>
    with TickerProviderStateMixin {
  late final Ticker _spinTicker;
  late final AnimationController _snapController;
  late final AnimationController _shapeController;
  final ValueNotifier<double> _angleDegNotifier = ValueNotifier<double>(0.0);

  Duration _lastTick = Duration.zero;
  double _snapStartDeg = 0.0;
  double _snapTargetDeg = 0.0;
  bool _isTrackSwitchSnap = false;

  double get _angleDeg => _angleDegNotifier.value;
  set _angleDeg(double v) {
    _angleDegNotifier.value = v;
    final spy = widget.angleSpy;
    if (spy != null) spy.value = v;
  }

  @override
  void initState() {
    super.initState();
    _angleDeg = widget.initialAngleDeg;
    _spinTicker = createTicker(_onSpinTick);
    _snapController = AnimationController(vsync: this)
      ..addListener(_onSnapTick)
      ..addStatusListener(_onSnapStatus);
    _shapeController = AnimationController(
      vsync: this,
      duration: WindChimeMotion.standard,
      value: (widget.isPlaying || widget.initialCircular) ? 1.0 : 0.0,
    );

    if (widget.isPlaying && widget.active) {
      _startSpinning();
    }
  }

  @override
  void didUpdateWidget(covariant WindChimeVinylDisc oldWidget) {
    super.didUpdateWidget(oldWidget);

    if (oldWidget.active != widget.active) {
      if (!widget.active) {
        if (_spinTicker.isActive) _spinTicker.stop();
        _snapController.stop();
        _isTrackSwitchSnap = false;
        return;
      } else if (widget.isPlaying) {
        _startSpinning();
        return;
      }
    }

    if (!widget.active) return;

    final bool playingChanged = oldWidget.isPlaying != widget.isPlaying;
    final bool trackChanged =
        widget.trackKey != null &&
        oldWidget.trackKey != null &&
        oldWidget.trackKey != widget.trackKey;

    if (playingChanged) {
      if (widget.isPlaying) {
        _startSpinning();
      } else if (!widget.holdShapeOnPause) {
        _beginSnapBack(forTrackSwitch: false);
      } else {
        if (_spinTicker.isActive) _spinTicker.stop();
        _snapController.stop();
      }
    } else if (trackChanged && widget.isPlaying) {
      if (widget.snapOnTrackChange) {
        // Exact original `glass_ui` track-switch upright snap while staying 100% circular!
        _beginSnapBack(forTrackSwitch: true);
      } else {
        // Horizontal sleeve-slide transition: fresh disc enters upright at 0° already spinning!
        _snapController.stop();
        _isTrackSwitchSnap = false;
        _angleDeg = 0.0;
        _lastTick = Duration.zero;
        _shapeController.value = 1.0;
        if (!_spinTicker.isActive) {
          _spinTicker.start();
        }
      }
    }
  }

  void _startSpinning() {
    _isTrackSwitchSnap = false;
    _snapController.stop();
    // Exact CSS `meta_img.css:44`: `transition: border-radius 0.3s ease`
    _shapeController.animateTo(1.0, curve: Curves.ease);
    if (!_spinTicker.isActive) {
      _lastTick = Duration.zero;
      _spinTicker.start();
    }
  }

  void _beginSnapBack({required bool forTrackSwitch}) {
    if (_spinTicker.isActive) {
      _spinTicker.stop();
    }
    _isTrackSwitchSnap = forTrackSwitch;
    if (forTrackSwitch) {
      // Stay circular throughout track-switch brief upright snap!
      _shapeController.animateTo(1.0, curve: Curves.ease);
    }

    final snap = WindChimeMotion.computeVinylSnapBack(_angleDeg);
    if ((snap.snapAngleDeg - _angleDeg).abs() < 0.2) {
      _angleDeg = snap.snapAngleDeg;
      if (forTrackSwitch && widget.isPlaying && widget.active) {
        _isTrackSwitchSnap = false;
        _startSpinning();
      } else if (!widget.isPlaying) {
        _shapeController.animateTo(0.0, curve: Curves.ease);
      }
      return;
    }

    _snapStartDeg = _angleDeg;
    _snapTargetDeg = snap.snapAngleDeg;
    _snapController
      ..duration = snap.duration
      ..reset()
      ..forward();
  }

  void _onSpinTick(Duration elapsed) {
    if (_lastTick == Duration.zero) {
      _lastTick = elapsed;
      return;
    }
    final dtSec = (elapsed - _lastTick).inMicroseconds / 1_000_000.0;
    _lastTick = elapsed;
    if (dtSec > 0 && dtSec < 0.25) {
      _angleDeg = _angleDeg + dtSec * WindChimeMotion.vinylDegreesPerSecond;
    }
  }

  void _onSnapTick() {
    final t = WindChimeMotion.gracefulSnap.transform(_snapController.value);
    _angleDeg = _snapStartDeg + (_snapTargetDeg - _snapStartDeg) * t;
  }

  void _onSnapStatus(AnimationStatus status) {
    if (status != AnimationStatus.completed) return;
    _angleDeg = _snapTargetDeg;
    if (_isTrackSwitchSnap) {
      _isTrackSwitchSnap = false;
      if (widget.isPlaying && widget.active) {
        _startSpinning();
      } else if (!widget.isPlaying) {
        _shapeController.animateTo(0.0, curve: Curves.ease);
      }
      return;
    }
    if (!widget.isPlaying) {
      // Only morph circle -> rounded square AFTER upright 360° alignment completes!
      _shapeController.animateTo(0.0, curve: Curves.ease);
    }
  }

  @override
  void dispose() {
    _spinTicker.dispose();
    _snapController.dispose();
    _shapeController.dispose();
    _angleDegNotifier.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // Cache cover image subtree across 120fps angle ticks; rebuild only on shape/cover/size change!
    final Widget discBody = AnimatedBuilder(
      animation: _shapeController,
      builder: (context, _) {
        final circleT = _shapeController.value.clamp(0.0, 1.0);
        final restRadius = widget.size * widget.restingRadiusFraction;
        final fullCircleRadius = widget.size * 0.5;
        final currentRadius =
            restRadius + (fullCircleRadius - restRadius) * circleT;
        final borderRadius = BorderRadius.circular(currentRadius);

        return Container(
          width: widget.size,
          height: widget.size,
          decoration: BoxDecoration(
            borderRadius: borderRadius,
            // Exact CSS `meta_img.css:42`: `box-shadow: 0 4px 8px rgba(71, 71, 71, 0.2)`
            boxShadow: widget.showShadow
                ? WindChimeGlassTheme.coverThumbShadows
                : WindChimeGlassTheme.coverThumbShadows,
          ),
          child: WindChimeCoverImage(
            coverPath: widget.coverPath,
            size: widget.size,
            borderRadius: borderRadius,
            cacheDimension: widget.size > 140 ? 720 : 128,
          ),
        );
      },
    );

    return RepaintBoundary(
      child: ValueListenableBuilder<double>(
        valueListenable: _angleDegNotifier,
        child: discBody,
        builder: (context, angleDeg, child) {
          return Transform.rotate(
            angle: angleDeg * math.pi / 180.0,
            child: child,
          );
        },
      ),
    );
  }
}
