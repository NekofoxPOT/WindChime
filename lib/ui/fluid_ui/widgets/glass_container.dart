import 'dart:ui';

import 'package:material_ui/material_ui.dart';
import 'package:windchime/ui/fluid_ui/theme/windchime_glass_theme.dart';
import 'package:windchime/ui/fluid_ui/widgets/feather_mask.dart';
import 'package:windchime/ui/fluid_ui/widgets/frosted_backdrop_host.dart';

/// Four canonical Liquid Glass optical materials (doc/02 §2.2).
enum WindChimeGlassMaterial {
  /// Material A (`.box_color`): 1px ice-white border + top skylight + bottom dark refraction + 15px inner glow.
  standard,

  /// Material A borderless variant (`.player_title` / `.player_sub_title`): inner glow without hard border.
  borderlessGlow,

  /// Material B (`.taskbar_page_screen`): 9-layer convex water-drop optical lens.
  lens,

  /// Material C (`.sleep_timer_toggle`): inverted top-dark / bottom-light recessed physical trough.
  recessed,
}

/// 100% pure native Flutter Liquid Glass container rendering genuine inner glow & optical refraction
/// via `CustomPainter` (solving Flutter's lack of native CSS `inset` box-shadow).
///
/// Automatically respects Material D adaptive backdrop blur: when `blurIntensity <= 10`
/// (or when `forceBackdropBlur` is true for always-floating layers like Taskbar/ChoiceBar),
/// enables local `BackdropFilter(sigmaX: backdropSigma, sigmaY: backdropSigma)`.
class WindChimeGlassContainer extends StatelessWidget {
  const WindChimeGlassContainer({
    super.key,
    required this.child,
    this.material = WindChimeGlassMaterial.standard,
    this.borderRadius = const BorderRadius.all(Radius.circular(25)),
    this.padding,
    this.width,
    this.height,
    this.alignment,
    this.forceBackdropBlur = false,
    this.backdropSigma = 10.0,
    this.surfaceTint,
    this.accentBorderColor,
  });

  final Widget child;
  final WindChimeGlassMaterial material;
  final BorderRadius borderRadius;
  final EdgeInsetsGeometry? padding;
  final double? width;
  final double? height;
  final AlignmentGeometry? alignment;
  final bool forceBackdropBlur;
  final double backdropSigma;
  final Color? surfaceTint;
  final Color? accentBorderColor;

  @override
  Widget build(BuildContext context) {
    final glass = WindChimeGlassTheme.of(context);
    final enableBlur =
        material != WindChimeGlassMaterial.lens &&
        (forceBackdropBlur ||
            (material != WindChimeGlassMaterial.recessed &&
                glass.useSecondaryBackdropBlur));

    final List<BoxShadow> outerShadows = switch (material) {
      WindChimeGlassMaterial.lens => const [
        // Exact `.taskbar_page_screen` outer shadows (`taskbar.css:101-102`) with `BlurStyle.outer`
        BoxShadow(
          color: Color.fromRGBO(0, 0, 0, 0.15),
          offset: Offset(0, 4),
          blurRadius: 16,
          blurStyle: BlurStyle.outer,
        ),
        BoxShadow(
          color: Color.fromRGBO(0, 0, 0, 0.10),
          offset: Offset(0, 2),
          blurRadius: 8,
          blurStyle: BlurStyle.outer,
        ),
      ],
      _ => const [],
    };

    Widget body = CustomPaint(
      foregroundPainter: _GlassOpticalPainter(
        material: material,
        borderRadius: borderRadius,
        borderColor: accentBorderColor ??
            (material == WindChimeGlassMaterial.lens
                ? glass.lensBorderColor
                : glass.glassBorderColor),
      ),
      child: Container(
        width: width,
        height: height,
        alignment: alignment,
        padding: padding,
        decoration: BoxDecoration(
          borderRadius: borderRadius,
          // D13: `.taskbar_page_screen` (lens) has ZERO milky fill — 100% transparent interior!
          color: surfaceTint ??
              (material == WindChimeGlassMaterial.recessed
                  ? glass.recessedTrackColor
                  : Colors.transparent),
        ),
        child: child,
      ),
    );

    if (enableBlur) {
      final bakedScope =
          !forceBackdropBlur &&
              glass.useSecondaryBackdropBlur &&
              WindChimeFeatherMask.isInside(context)
          ? WindChimeFrostedBackdropScope.maybeOf(context)
          : null;
      if (bakedScope != null) {
        body = ClipRRect(
          borderRadius: borderRadius,
          child: WindChimeViewportBlurredFill(
            borderRadius: borderRadius,
            scope: bakedScope,
            child: body,
          ),
        );
      } else {
        body = ClipRRect(
          borderRadius: borderRadius,
          child: BackdropFilter(
            filter: ImageFilter.blur(
              sigmaX: backdropSigma,
              sigmaY: backdropSigma,
            ),
            child: body,
          ),
        );
      }
    } else {
      body = ClipRRect(borderRadius: borderRadius, child: body);
    }

    if (outerShadows.isNotEmpty) {
      return DecoratedBox(
        decoration: BoxDecoration(
          borderRadius: borderRadius,
          boxShadow: outerShadows,
        ),
        child: body,
      );
    }
    return body;
  }
}

/// GPU-native optical glass painter replicating CSS `.box_color` / `.taskbar_page_screen`
/// inner glow, skylight highlight, bottom refraction, and crisp 1px ice-white rim using
/// analytic clipped strokes & directional gradients — ZERO offscreen `MaskFilter.blur` passes
/// for cards/buttons so scrolling and 120fps animations stay rock-solid!
class _GlassOpticalPainter extends CustomPainter {
  const _GlassOpticalPainter({
    required this.material,
    required this.borderRadius,
    required this.borderColor,
  });

  final WindChimeGlassMaterial material;
  final BorderRadius borderRadius;
  final Color borderColor;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final rect = Offset.zero & size;
    final rrect = borderRadius.toRRect(rect);

    canvas.save();
    canvas.clipRRect(rrect);

    switch (material) {
      case WindChimeGlassMaterial.standard:
        // Exact CSS `.box_color` analytic glow + bevel (0 offscreen render targets!):
        // inset 0 0 15px white 0.30 + inset 0 1px 2px white 0.80 + inset 0 -1px 2px black 0.10
        _paintAnalyticInnerGlow(canvas, rrect, intensity: 1.0);
        _paintDirectionalBevel(
          canvas,
          rect,
          rrect,
          topColor: const Color.fromRGBO(255, 255, 255, 0.78),
          bottomColor: const Color.fromRGBO(0, 0, 0, 0.10),
        );
        _paintBorder(canvas, rrect, borderColor, 1.0);
        break;

      case WindChimeGlassMaterial.borderlessGlow:
        _paintAnalyticInnerGlow(canvas, rrect, intensity: 0.92);
        _paintDirectionalBevel(
          canvas,
          rect,
          rrect,
          topColor: const Color.fromRGBO(255, 255, 255, 0.72),
          bottomColor: const Color.fromRGBO(0, 0, 0, 0.08),
        );
        break;

      case WindChimeGlassMaterial.lens:
        // Exact CSS `.taskbar_page_screen` transparent water-drop lens (`taskbar.css:99-111`):
        // Crystal-clear transparent center with smooth continuous white rim glow & crisp outer lip!
        _paintLensInnerGlow(canvas, rrect);
        _paintDirectionalBevel(
          canvas,
          rect,
          rrect,
          topColor: const Color.fromRGBO(255, 255, 255, 0.85),
          bottomColor: const Color.fromRGBO(0, 0, 0, 0.14),
          topStroke: 1.6,
          bottomStroke: 1.4,
        );
        _paintBorder(canvas, rrect, borderColor, 1.0);
        break;

      case WindChimeGlassMaterial.recessed:
        // Inverted top-dark / bottom-light recessed physical trough (`files_detail..css:178-181`)
        _paintDirectionalBevel(
          canvas,
          rect,
          rrect,
          topColor: const Color.fromRGBO(0, 0, 0, 0.16),
          bottomColor: const Color.fromRGBO(255, 255, 255, 0.16),
          topStroke: 2.4,
          bottomStroke: 1.6,
        );
        _paintBorder(canvas, rrect, borderColor, 1.0);
        break;
    }

    canvas.restore();
  }

  /// Ultra-smooth multi-step analytic inner glow matching CSS `inset 0 0 15px rgba(255,255,255,0.30)`
  /// with zero `MaskFilter.blur` offscreen allocation and sub-8-bit step deltas (zero visible banding on dark covers).
  void _paintAnalyticInnerGlow(
    Canvas canvas,
    RRect rrect, {
    required double intensity,
  }) {
    final paint = Paint()..style = PaintingStyle.stroke;
    // 10 tightly spaced clipped strokes: each step delta is <= 0.022 alpha (< 6/255),
    // eliminating concentric banding on dark covers while staying 100% GPU-native!
    const rings = <(double, double)>[
      (26.0, 0.012),
      (22.0, 0.014),
      (18.0, 0.016),
      (15.0, 0.018),
      (12.0, 0.020),
      (9.5, 0.022),
      (7.0, 0.024),
      (5.0, 0.026),
      (3.2, 0.028),
      (1.8, 0.030),
    ];
    for (final (w, a) in rings) {
      paint
        ..strokeWidth = w
        ..color = Color.fromRGBO(255, 255, 255, (a * intensity).clamp(0.0, 1.0));
      canvas.drawRRect(rrect, paint);
    }
  }

  /// Luminous convex water-drop inner halo matching `.taskbar_page_screen`:
  /// `inset 0 0 30px white 0.25` + `inset 0 0 15px white 0.15`, keeping the very center crystal clear
  /// with zero concentric banding even on pure dark covers!
  void _paintLensInnerGlow(Canvas canvas, RRect rrect) {
    final paint = Paint()..style = PaintingStyle.stroke;
    const rings = <(double, double)>[
      (34.0, 0.012),
      (29.0, 0.014),
      (24.0, 0.016),
      (20.0, 0.018),
      (16.0, 0.020),
      (13.0, 0.022),
      (10.0, 0.024),
      (7.5, 0.026),
      (5.2, 0.028),
      (3.4, 0.032),
      (2.0, 0.038),
    ];
    for (final (w, a) in rings) {
      paint
        ..strokeWidth = w
        ..color = Color.fromRGBO(255, 255, 255, a);
      canvas.drawRRect(rrect, paint);
    }
  }

  void _paintDirectionalBevel(
    Canvas canvas,
    Rect rect,
    RRect rrect, {
    required Color topColor,
    required Color bottomColor,
    double topStroke = 2.0,
    double bottomStroke = 1.8,
  }) {
    final topPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = topStroke
      ..shader = LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [topColor, topColor.withValues(alpha: 0.0)],
        stops: const [0.0, 0.34],
      ).createShader(rect);
    canvas.drawRRect(rrect.shift(const Offset(0, 0.9)), topPaint);

    final bottomPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = bottomStroke
      ..shader = LinearGradient(
        begin: Alignment.bottomCenter,
        end: Alignment.topCenter,
        colors: [bottomColor, bottomColor.withValues(alpha: 0.0)],
        stops: const [0.0, 0.34],
      ).createShader(rect);
    canvas.drawRRect(rrect.shift(const Offset(0, -0.9)), bottomPaint);
  }

  void _paintBorder(Canvas canvas, RRect rrect, Color color, double width) {
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = width
      ..color = color;
    canvas.drawRRect(rrect.deflate(width * 0.5), paint);
  }

  @override
  bool shouldRepaint(covariant _GlassOpticalPainter oldDelegate) {
    return oldDelegate.material != material ||
        oldDelegate.borderRadius != borderRadius ||
        oldDelegate.borderColor != borderColor;
  }
}
