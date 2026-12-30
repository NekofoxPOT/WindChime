import 'package:material_ui/material_ui.dart';

/// Animated racing-style triple chevron directional indicator (`›››` / `⌄⌄⌄`)
/// used in the Player progress bar audio brief (W40 #3) and vertical 4-stage
/// Audio Signal Path overlay (W40 #5).
class WindChimeRacingChevrons extends StatefulWidget {
  const WindChimeRacingChevrons({
    super.key,
    this.direction = AxisDirection.right,
    required this.color,
    this.size = 11.0,
    this.animate = true,
    this.phaseOffset = 0.0,
  });

  final AxisDirection direction;
  final Color color;
  final double size;
  final bool animate;
  final double phaseOffset;

  @override
  State<WindChimeRacingChevrons> createState() =>
      _WindChimeRacingChevronsState();
}

class _WindChimeRacingChevronsState extends State<WindChimeRacingChevrons>
    with SingleTickerProviderStateMixin {
  late final AnimationController _ctrl;

  @override
  void initState() {
    super.initState();
    _ctrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1150),
    );
    if (widget.animate) {
      _ctrl.repeat();
    }
  }

  @override
  void didUpdateWidget(covariant WindChimeRacingChevrons oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.animate != oldWidget.animate) {
      if (widget.animate) {
        _ctrl.repeat();
      } else {
        _ctrl.stop();
      }
    }
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final isVertical = widget.direction == AxisDirection.down;
    final totalW = isVertical ? widget.size * 1.45 : widget.size * 2.15;
    final totalH = isVertical ? widget.size * 2.0 : widget.size * 1.15;

    return RepaintBoundary(
      child: SizedBox(
        width: totalW,
        height: totalH,
        child: AnimatedBuilder(
          animation: _ctrl,
          builder: (_, _) => CustomPaint(
            painter: _RacingChevronsPainter(
              progress: (_ctrl.value + widget.phaseOffset) % 1.0,
              color: widget.color,
              isVertical: isVertical,
            ),
          ),
        ),
      ),
    );
  }
}

class _RacingChevronsPainter extends CustomPainter {
  const _RacingChevronsPainter({
    required this.progress,
    required this.color,
    required this.isVertical,
  });

  final double progress;
  final Color color;
  final bool isVertical;

  @override
  void paint(Canvas canvas, Size size) {
    final strokeW = isVertical
        ? (size.width * 0.13).clamp(1.2, 2.0)
        : (size.height * 0.14).clamp(1.1, 1.8);

    // Traveling peak sweeps cleanly across 0 -> 1 -> 2 -> wrap
    final wave = progress * 3.0;
    for (int i = 0; i < 3; i++) {
      double dist = (wave - i) % 3.0;
      if (dist > 1.5) dist = 3.0 - dist;
      final intensity = (1.0 - (dist / 1.15)).clamp(0.0, 1.0);
      final alpha = (0.24 + intensity * 0.76) * color.a;
      final paint = Paint()
        ..color = color.withValues(alpha: alpha.clamp(0.0, 1.0))
        ..style = PaintingStyle.stroke
        ..strokeWidth = strokeW + intensity * 0.35
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round
        ..isAntiAlias = true;

      final path = Path();
      if (isVertical) {
        final cy = size.height * (0.20 + i * 0.28);
        final halfW = size.width * 0.30;
        final tipDrop = size.height * 0.16;
        final cx = size.width * 0.50;
        path
          ..moveTo(cx - halfW, cy - tipDrop * 0.5)
          ..lineTo(cx, cy + tipDrop * 0.5)
          ..lineTo(cx + halfW, cy - tipDrop * 0.5);
      } else {
        final cx = size.width * (0.20 + i * 0.30);
        final halfH = size.height * 0.32;
        final tipShift = size.width * 0.14;
        final cy = size.height * 0.50;
        path
          ..moveTo(cx - tipShift * 0.5, cy - halfH)
          ..lineTo(cx + tipShift * 0.5, cy)
          ..lineTo(cx - tipShift * 0.5, cy + halfH);
      }
      canvas.drawPath(path, paint);
    }
  }

  @override
  bool shouldRepaint(covariant _RacingChevronsPainter oldDelegate) {
    return oldDelegate.progress != progress ||
        oldDelegate.color != color ||
        oldDelegate.isVertical != isVertical;
  }
}
