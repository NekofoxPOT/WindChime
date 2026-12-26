import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:windchime/app/theme/windchime_glass_theme.dart';
import 'package:windchime/app/theme/windchime_motion.dart';
import 'package:windchime/app/widgets/glass_container.dart';

/// 1:1 original `glass_ui` Symmetric Double-Capsule Liquid Progress Bar
/// (`player_controller.css:59-118`, `taskbar/js/event_listener.js:274-287`, `update.js:67-107`):
///
/// - 100% opaque `active_color` liquid fill with symmetric double-capsule geometry
///   (`width: 2*ratio*W, left: -ratio*W`) so even 0.1% progress stays full and rounded.
/// - Exact 3-state fill transition:
///   1. Tap jump (within first 100ms of pointer-down) & reset-to-0 (`positionMs == 0`):
///      smooth **`100ms ease`** glide!
///   2. Continuous drag scrub (> 100ms): **0ms** instantaneous finger tracking!
///   3. Normal 5Hz playback ticks: **0ms** direct update.
/// - Pressing scales the whole bar to `1.05` over **`300ms jelly`**.
class WindChimeCapsuleProgressBar extends StatefulWidget {
  const WindChimeCapsuleProgressBar({
    super.key,
    required this.positionMs,
    required this.durationMs,
    this.onSeekCommit,
    this.onScrubStart,
    this.onScrubUpdate,
    this.onScrubCancel,
    this.height = 25.0,
    this.showTimeLabels = true,
    this.interactive = true,
  });

  final int positionMs;
  final int durationMs;
  final ValueChanged<int>? onSeekCommit;
  final VoidCallback? onScrubStart;
  final ValueChanged<int>? onScrubUpdate;
  final VoidCallback? onScrubCancel;
  final double height;
  final bool showTimeLabels;
  final bool interactive;

  @override
  State<WindChimeCapsuleProgressBar> createState() =>
      _WindChimeCapsuleProgressBarState();
}

class _WindChimeCapsuleProgressBarState
    extends State<WindChimeCapsuleProgressBar> {
  bool _dragging = false;
  double? _dragRatio;
  bool _animateGlide = false;
  Timer? _glideTimer;
  int? _activePointer;

  @override
  void didUpdateWidget(covariant WindChimeCapsuleProgressBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    // Exact `update.js:71-76`: smooth 100ms ease retract when resetting to 0 on track switch
    if (widget.positionMs == 0 && oldWidget.positionMs > 0 && !_dragging) {
      _triggerTransientGlide();
    }
  }

  @override
  void dispose() {
    _glideTimer?.cancel();
    if (_dragging) {
      _dragging = false;
      widget.onScrubCancel?.call();
    }
    super.dispose();
  }

  void _triggerTransientGlide() {
    _glideTimer?.cancel();
    setState(() => _animateGlide = true);
    _glideTimer = Timer(const Duration(milliseconds: 100), () {
      if (!mounted) return;
      setState(() => _animateGlide = false);
    });
  }

  double get _effectiveRatio {
    if (_dragging && _dragRatio != null) return _dragRatio!;
    if (widget.durationMs <= 0) return 0.0;
    return (widget.positionMs / widget.durationMs).clamp(0.0, 1.0);
  }

  int get _effectivePositionMs {
    if (_dragging && _dragRatio != null && widget.durationMs > 0) {
      return (_dragRatio! * widget.durationMs).round();
    }
    return widget.positionMs;
  }

  void _updateFromLocalDx(double localDx, double width) {
    if (width <= 0) return;
    final nextRatio = (localDx / width).clamp(0.0, 1.0);
    setState(() {
      _dragging = true;
      _dragRatio = nextRatio;
    });
    if (widget.durationMs > 0) {
      widget.onScrubUpdate?.call((nextRatio * widget.durationMs).round());
    }
  }

  void _commitDrag() {
    final ratio = _dragRatio;
    _activePointer = null;
    setState(() {
      _dragging = false;
      _dragRatio = null;
    });
    if (ratio != null && widget.durationMs > 0) {
      widget.onSeekCommit?.call((ratio * widget.durationMs).round());
    }
  }

  void _cancelDrag() {
    final wasDragging = _dragging;
    _activePointer = null;
    setState(() {
      _dragging = false;
      _dragRatio = null;
    });
    if (wasDragging) {
      widget.onScrubCancel?.call();
    }
  }

  @override
  Widget build(BuildContext context) {
    final glass = WindChimeGlassTheme.of(context);
    final ratio = _effectiveRatio;
    final radius = widget.height * 0.5;
    final borderRadius = BorderRadius.circular(radius);

    return LayoutBuilder(
      builder: (context, constraints) {
        final barWidth = constraints.maxWidth;

        Widget bar = AnimatedScale(
          scale: _dragging ? WindChimeMotion.scaleProgressFocus : 1.0,
          duration: WindChimeMotion.standard,
          curve: WindChimeMotion.jelly,
          child: RepaintBoundary(
            child: WindChimeGlassContainer(
              height: widget.height,
              borderRadius: borderRadius,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  TweenAnimationBuilder<double>(
                    tween: Tween<double>(end: ratio),
                    duration: _animateGlide
                        ? const Duration(milliseconds: 100)
                        : Duration.zero,
                    curve: Curves.ease,
                    builder: (_, animatedRatio, _) => CustomPaint(
                      painter: WindChimeCapsuleLiquidPainter(
                        ratio: animatedRatio,
                        // Exact `player_controller.css`: 100% opaque `active_color`
                        fillColor: glass.accentColor,
                      ),
                    ),
                  ),
                  if (widget.showTimeLabels)
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 10),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Text(
                            formatDurationMs(_effectivePositionMs),
                            style: TextStyle(
                              fontSize: 10,
                              fontWeight: FontWeight.w700,
                              color: glass.foregroundStrongColor,
                              fontFeatures: const [
                                FontFeature.tabularFigures(),
                              ],
                            ),
                          ),
                          Text(
                            formatDurationMs(widget.durationMs),
                            style: TextStyle(
                              fontSize: 10,
                              fontWeight: FontWeight.w700,
                              color: glass.foregroundStrongColor,
                              fontFeatures: const [
                                FontFeature.tabularFigures(),
                              ],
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

        if (!widget.interactive) return bar;

        // Raw Listener gives 0ms scale-up + 100ms ease tap-jump glide + 0ms drag follow!
        return Listener(
          behavior: HitTestBehavior.opaque,
          onPointerDown: (e) {
            if (_activePointer != null) return;
            _activePointer = e.pointer;
            _triggerTransientGlide();
            widget.onScrubStart?.call();
            _updateFromLocalDx(e.localPosition.dx, barWidth);
          },
          onPointerMove: (e) {
            if (_activePointer != e.pointer) return;
            _updateFromLocalDx(e.localPosition.dx, barWidth);
          },
          onPointerUp: (e) {
            if (_activePointer != e.pointer) return;
            _commitDrag();
          },
          onPointerCancel: (e) {
            if (_activePointer != e.pointer) return;
            _cancelDrag();
          },
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 48),
            child: Center(child: bar),
          ),
        );
      },
    );
  }
}

/// Analytic, clip-free stadium liquid fill painter shared by the progress bar,
/// morphing volume capsule, and Settings sliders.
///
/// Computes the exact closed-form intersection of two full-radius circles when
/// `0 < fillWidth < height` (zero negative-X protrusion, zero `canvas.clipRRect`
/// aliasing/bleed artifacts on OHOS Impeller Vulkan!).
class WindChimeCapsuleLiquidPainter extends CustomPainter {
  const WindChimeCapsuleLiquidPainter({
    required this.ratio,
    required this.fillColor,
  });

  final double ratio;
  final Color fillColor;

  /// Builds the exact liquid fill [Path] strictly bounded within `[0..w] x [0..h]`.
  static Path? buildLiquidPath(Size size, double ratio) {
    final clamped = ratio.clamp(0.0, 1.0);
    if (size.isEmpty || clamped <= 0.0001) return null;
    final w = size.width;
    final h = size.height;
    final r = math.min(w, h) * 0.5;
    final fillRight = (clamped * w).clamp(0.0, w);
    if (fillRight <= 0.05) return null;

    if (fillRight >= 2.0 * r) {
      return Path()..addRRect(
        RRect.fromLTRBR(0.0, 0.0, fillRight, h, Radius.circular(r)),
      );
    }

    // Exact lens-shaped intersection of two circles of radius `r` centered at
    // `(r, cy)` and `(fillRight - r, cy)`. Never extends outside `[0..fillRight]`.
    final cy = h * 0.5;
    final xm = fillRight * 0.5;
    final cosTheta = ((r - xm) / r).clamp(-1.0, 1.0);
    final theta = math.acos(cosTheta);
    final leftCircle = Rect.fromCircle(center: Offset(r, cy), radius: r);
    final rightCircle = Rect.fromCircle(
      center: Offset(fillRight - r, cy),
      radius: r,
    );
    return Path()
      ..arcTo(leftCircle, math.pi - theta, 2.0 * theta, true)
      ..arcTo(rightCircle, -theta, 2.0 * theta, false)
      ..close();
  }

  @override
  void paint(Canvas canvas, Size size) {
    final clamped = ratio.clamp(0.0, 1.0);
    if (size.isEmpty || clamped <= 0.0001) return;
    final r = math.min(size.width, size.height) * 0.5;
    final fillRight = (clamped * size.width).clamp(0.0, size.width);
    if (fillRight <= 0.05) return;

    final fillPaint = Paint()
      ..color = fillColor
      ..isAntiAlias = true
      ..style = PaintingStyle.fill;

    if (fillRight >= 2.0 * r) {
      canvas.drawRRect(
        RRect.fromLTRBR(0.0, 0.0, fillRight, size.height, Radius.circular(r)),
        fillPaint,
      );
      return;
    }

    final path = buildLiquidPath(size, ratio);
    if (path != null) {
      canvas.drawPath(path, fillPaint);
    }
  }

  @override
  bool shouldRepaint(covariant WindChimeCapsuleLiquidPainter oldDelegate) {
    return oldDelegate.ratio != ratio || oldDelegate.fillColor != fillColor;
  }
}
