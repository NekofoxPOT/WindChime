import 'dart:math' as math;

import 'package:flutter/scheduler.dart';
import 'package:material_ui/material_ui.dart';
import 'package:windchime/app/theme/windchime_glass_theme.dart';
import 'package:windchime/app/theme/windchime_motion.dart';
import 'package:windchime/app/widgets/ambient_cover_backdrop.dart';

/// Signature WindChime Vinyl Album Disc implementing exact `doc/02 §3.3 #2` physics:
///
/// - Playing: morphs smoothly into a 100% circular vinyl record (`300ms`) and rotates
///   continuously at `22.5°/s` (16s per revolution) using unbounded cumulative angle.
/// - Paused: NEVER squares while tilted! Immediately computes nearest `360°` upright angle,
///   decelerates cleanly (`Curves.fastOutSlowIn`, `<= 1.0s`), and ONLY after returning to
///   upright `0°` morphs corners back to `restingRadiusFraction` (`5%` main / `25%` mini).
/// - Resuming mid-snap immediately cancels snap-back and resumes spinning with zero glitch
///   (permanently eliminating legacy `setTimeout` race bug `doc/06` B3).
class WindChimeVinylDisc extends StatefulWidget {
  const WindChimeVinylDisc({
    super.key,
    required this.coverPath,
    required this.size,
    required this.isPlaying,
    this.restingRadiusFraction = 0.05,
    this.showShadow = true,
  });

  final String? coverPath;
  final double size;
  final bool isPlaying;
  final double restingRadiusFraction;
  final bool showShadow;

  @override
  State<WindChimeVinylDisc> createState() => _WindChimeVinylDiscState();
}

class _WindChimeVinylDiscState extends State<WindChimeVinylDisc>
    with TickerProviderStateMixin {
  late final Ticker _spinTicker;
  late final AnimationController _snapController;
  late final AnimationController _shapeController;

  Duration _lastTick = Duration.zero;
  double _angleDeg = 0.0;
  double _snapStartDeg = 0.0;
  double _snapTargetDeg = 0.0;

  @override
  void initState() {
    super.initState();
    _spinTicker = createTicker(_onSpinTick);
    _snapController = AnimationController(vsync: this)
      ..addListener(_onSnapTick)
      ..addStatusListener(_onSnapStatus);
    _shapeController = AnimationController(
      vsync: this,
      duration: WindChimeMotion.standard,
      value: widget.isPlaying ? 1.0 : 0.0,
    );

    if (widget.isPlaying) {
      _startSpinning();
    }
  }

  @override
  void didUpdateWidget(covariant WindChimeVinylDisc oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.isPlaying != widget.isPlaying) {
      if (widget.isPlaying) {
        _startSpinning();
      } else {
        _beginSnapBackThenSquare();
      }
    }
  }

  void _startSpinning() {
    // Cancel any in-flight snap-back without resetting current angle (zero jump!)
    _snapController.stop();
    // Exact CSS `meta_img.css:44`: `transition: border-radius 0.3s ease` (smooth, zero clamp-stall!)
    _shapeController.animateTo(1.0, curve: Curves.ease);
    if (!_spinTicker.isActive) {
      _lastTick = Duration.zero;
      _spinTicker.start();
    }
  }

  void _beginSnapBackThenSquare() {
    if (_spinTicker.isActive) {
      _spinTicker.stop();
    }
    final snap = WindChimeMotion.computeVinylSnapBack(_angleDeg);
    if ((snap.snapAngleDeg - _angleDeg).abs() < 0.2) {
      _angleDeg = snap.snapAngleDeg;
      _shapeController.animateTo(0.0, curve: Curves.ease);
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
      setState(() {
        _angleDeg += dtSec * WindChimeMotion.vinylDegreesPerSecond;
      });
    }
  }

  void _onSnapTick() {
    final t = WindChimeMotion.gracefulSnap.transform(_snapController.value);
    setState(() {
      _angleDeg = _snapStartDeg + (_snapTargetDeg - _snapStartDeg) * t;
    });
  }

  void _onSnapStatus(AnimationStatus status) {
    if (status == AnimationStatus.completed && !widget.isPlaying) {
      _angleDeg = _snapTargetDeg;
      // Only morph back from circle -> rounded square AFTER upright 360° alignment completes!
      _shapeController.animateTo(0.0, curve: Curves.ease);
    }
  }

  @override
  void dispose() {
    _spinTicker.dispose();
    _snapController.dispose();
    _shapeController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final angleRad = _angleDeg * math.pi / 180.0;
    return AnimatedBuilder(
      animation: _shapeController,
      builder: (context, child) {
        final circleT = _shapeController.value.clamp(0.0, 1.0);
        final restRadius = widget.size * widget.restingRadiusFraction;
        final fullCircleRadius = widget.size * 0.5;
        final currentRadius =
            restRadius + (fullCircleRadius - restRadius) * circleT;
        final borderRadius = BorderRadius.circular(currentRadius);

        return Transform.rotate(
          angle: angleRad,
          child: Container(
            width: widget.size,
            height: widget.size,
            decoration: BoxDecoration(
              borderRadius: borderRadius,
              boxShadow: widget.showShadow
                  ? const [
                      BoxShadow(
                        color: Color.fromRGBO(71, 71, 71, 0.20),
                        offset: Offset(0, 6),
                        blurRadius: 16,
                      ),
                    ]
                  : WindChimeGlassTheme.coverThumbShadows,
            ),
            child: WindChimeCoverImage(
              coverPath: widget.coverPath,
              size: widget.size,
              borderRadius: borderRadius,
              cacheDimension: widget.size > 140 ? 720 : 128,
            ),
          ),
        );
      },
    );
  }
}
