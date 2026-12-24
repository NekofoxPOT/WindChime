import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:windchime/ui/fluid_ui/theme/windchime_glass_theme.dart';
import 'package:windchime/ui/fluid_ui/theme/windchime_motion.dart';
import 'package:windchime/ui/fluid_ui/widgets/glass_container.dart';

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
                      painter: _DoubleCapsuleLiquidPainter(
                        ratio: animatedRatio,
                        // Exact `player_controller.css`: 100% opaque `active_color`
                        fillColor: glass.accentColor,
                        radius: radius,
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

class _DoubleCapsuleLiquidPainter extends CustomPainter {
  const _DoubleCapsuleLiquidPainter({
    required this.ratio,
    required this.fillColor,
    required this.radius,
  });

  final double ratio;
  final Color fillColor;
  final double radius;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty || ratio <= 0.0001) return;
    final outerRRect = RRect.fromRectAndRadius(
      Offset.zero & size,
      Radius.circular(radius),
    );
    canvas.save();
    canvas.clipRRect(outerRRect);

    // Exact CSS double-capsule geometry (`width: ratio*2*W, left: -ratio*W`):
    // left = -ratio*W, right = +ratio*W -> rounded right meniscus even at 0.1%!
    final clamped = ratio.clamp(0.0, 1.0);
    final fillRight = clamped * size.width;
    final liquidRect = Rect.fromLTRB(-fillRight, 0, fillRight, size.height);
    final liquidRRect = RRect.fromRectAndRadius(
      liquidRect,
      Radius.circular(radius),
    );

    final fillPaint = Paint()
      ..color = fillColor
      ..isAntiAlias = true;
    canvas.drawRRect(liquidRRect, fillPaint);

    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _DoubleCapsuleLiquidPainter oldDelegate) {
    return oldDelegate.ratio != ratio ||
        oldDelegate.fillColor != fillColor ||
        oldDelegate.radius != radius;
  }
}
