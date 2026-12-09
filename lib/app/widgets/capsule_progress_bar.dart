import 'package:material_ui/material_ui.dart';
import 'package:windchime/app/theme/windchime_glass_theme.dart';
import 'package:windchime/app/theme/windchime_motion.dart';
import 'package:windchime/app/widgets/glass_container.dart';

/// Symmetric Double-Capsule Liquid Progress Bar (doc/02 §3.3 #1 & doc/03 §2.4).
///
/// Renders the liquid accent column via a single anti-aliased `CustomPainter` clipped to
/// the outer capsule with a left anchor at `-radius` and a rounded right meniscus, so even
/// at 0.1% progress the liquid head stays full and round without corner collapse.
/// Pressing expands the entire capsule to `scale(1.05)` with tactile jelly motion.
class WindChimeCapsuleProgressBar extends StatefulWidget {
  const WindChimeCapsuleProgressBar({
    super.key,
    required this.positionMs,
    required this.durationMs,
    this.onSeekCommit,
    this.onScrubStart,
    this.onScrubUpdate,
    this.height = 26.0,
    this.showTimeLabels = true,
    this.interactive = true,
  });

  final int positionMs;
  final int durationMs;
  final ValueChanged<int>? onSeekCommit;
  final VoidCallback? onScrubStart;
  final ValueChanged<int>? onScrubUpdate;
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
    setState(() {
      _dragging = false;
      _dragRatio = null;
    });
    if (ratio != null && widget.durationMs > 0) {
      widget.onSeekCommit?.call((ratio * widget.durationMs).round());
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
          duration: WindChimeMotion.fast,
          curve: WindChimeMotion.jelly,
          child: WindChimeGlassContainer(
            height: widget.height,
            borderRadius: borderRadius,
            child: Stack(
              fit: StackFit.expand,
              children: [
                CustomPaint(
                  painter: _DoubleCapsuleLiquidPainter(
                    ratio: ratio,
                    fillColor: glass.accentColor.withValues(alpha: 0.72),
                    highlightColor: Colors.white.withValues(alpha: 0.35),
                    radius: radius,
                  ),
                ),
                if (widget.showTimeLabels)
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Text(
                          formatDurationMs(_effectivePositionMs),
                          style: TextStyle(
                            fontSize: 10.5,
                            fontWeight: FontWeight.w700,
                            color: glass.foregroundStrongColor,
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                        ),
                        Text(
                          formatDurationMs(widget.durationMs),
                          style: TextStyle(
                            fontSize: 10.5,
                            fontWeight: FontWeight.w700,
                            color: glass.foregroundStrongColor,
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
        );

        if (!widget.interactive) return bar;

        // 48dp touch envelope wrapping the sleek 26dp optical capsule
        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTapDown: (details) {
            widget.onScrubStart?.call();
            _updateFromLocalDx(details.localPosition.dx, barWidth);
          },
          onTapUp: (_) => _commitDrag(),
          onTapCancel: () => setState(() {
            _dragging = false;
            _dragRatio = null;
          }),
          onHorizontalDragStart: (details) {
            widget.onScrubStart?.call();
            _updateFromLocalDx(details.localPosition.dx, barWidth);
          },
          onHorizontalDragUpdate: (details) {
            _updateFromLocalDx(details.localPosition.dx, barWidth);
          },
          onHorizontalDragEnd: (_) => _commitDrag(),
          onHorizontalDragCancel: () => setState(() {
            _dragging = false;
            _dragRatio = null;
          }),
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
    required this.highlightColor,
    required this.radius,
  });

  final double ratio;
  final Color fillColor;
  final Color highlightColor;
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

    // Symmetric double-capsule geometry: left edge anchored at -radius so the
    // visible liquid meniscus on the right stays cleanly semicircular even at 0.1%.
    final fillRight = (ratio.clamp(0.0, 1.0)) * size.width;
    final liquidRect = Rect.fromLTRB(-radius, 0, fillRight, size.height);
    final liquidRRect = RRect.fromRectAndRadius(
      liquidRect,
      Radius.circular(radius),
    );

    final fillPaint = Paint()
      ..color = fillColor
      ..isAntiAlias = true;
    canvas.drawRRect(liquidRRect, fillPaint);

    // Subtle top specular sheen across the liquid column
    final sheenPaint = Paint()
      ..shader = LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [highlightColor, Colors.transparent],
        stops: const [0.0, 0.55],
      ).createShader(Offset.zero & size);
    canvas.drawRRect(liquidRRect, sheenPaint);

    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _DoubleCapsuleLiquidPainter oldDelegate) {
    return oldDelegate.ratio != ratio ||
        oldDelegate.fillColor != fillColor ||
        oldDelegate.radius != radius;
  }
}
