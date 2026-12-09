import 'dart:ui';

import 'package:material_ui/material_ui.dart';
import 'package:windchime/app/theme/windchime_glass_theme.dart';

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
        forceBackdropBlur ||
        (material != WindChimeGlassMaterial.recessed &&
            glass.useSecondaryBackdropBlur);

    final List<BoxShadow> outerShadows = switch (material) {
      WindChimeGlassMaterial.lens => const [
        BoxShadow(
          color: Color.fromRGBO(0, 0, 0, 0.15),
          offset: Offset(0, 4),
          blurRadius: 20,
        ),
        BoxShadow(
          color: Color.fromRGBO(0, 0, 0, 0.10),
          offset: Offset(0, 2),
          blurRadius: 10,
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
          color: surfaceTint ??
              (material == WindChimeGlassMaterial.recessed
                  ? glass.recessedTrackColor
                  : Colors.transparent),
        ),
        child: child,
      ),
    );

    if (enableBlur) {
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

/// Paints exact CSS-equivalent `inset` optical shadows, skylight highlight, bottom dark refraction,
/// volumetric lens glow, and crisp 1px ice-white rim using clipped even-odd inverted paths.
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
        _paintInsetShadow(
          canvas,
          rect,
          rrect,
          offset: Offset.zero,
          blurSigma: 7.5,
          color: const Color.fromRGBO(255, 255, 255, 0.30),
        );
        _paintInsetShadow(
          canvas,
          rect,
          rrect,
          offset: const Offset(0, 1),
          blurSigma: 1.2,
          color: const Color.fromRGBO(255, 255, 255, 0.80),
        );
        _paintInsetShadow(
          canvas,
          rect,
          rrect,
          offset: const Offset(0, -1),
          blurSigma: 1.2,
          color: const Color.fromRGBO(0, 0, 0, 0.12),
        );
        _paintBorder(canvas, rrect, borderColor, 1.0);
        break;

      case WindChimeGlassMaterial.borderlessGlow:
        _paintInsetShadow(
          canvas,
          rect,
          rrect,
          offset: Offset.zero,
          blurSigma: 7.5,
          color: const Color.fromRGBO(255, 255, 255, 0.28),
        );
        _paintInsetShadow(
          canvas,
          rect,
          rrect,
          offset: const Offset(0, 1),
          blurSigma: 1.2,
          color: const Color.fromRGBO(255, 255, 255, 0.72),
        );
        _paintInsetShadow(
          canvas,
          rect,
          rrect,
          offset: const Offset(0, -1),
          blurSigma: 1.2,
          color: const Color.fromRGBO(0, 0, 0, 0.10),
        );
        break;

      case WindChimeGlassMaterial.lens:
        // 9-layer convex water-drop optical recipe (doc/02 §2.2 Material B)
        _paintInsetShadow(
          canvas,
          rect,
          rrect,
          offset: Offset.zero,
          blurSigma: 14.0,
          color: const Color.fromRGBO(255, 255, 255, 0.25),
        );
        _paintInsetShadow(
          canvas,
          rect,
          rrect,
          offset: Offset.zero,
          blurSigma: 7.0,
          color: const Color.fromRGBO(255, 255, 255, 0.16),
        );
        _paintInsetShadow(
          canvas,
          rect,
          rrect,
          offset: const Offset(0, 2),
          blurSigma: 2.2,
          color: const Color.fromRGBO(255, 255, 255, 0.90),
        );
        _paintInsetShadow(
          canvas,
          rect,
          rrect,
          offset: const Offset(0, 1),
          blurSigma: 1.0,
          color: const Color.fromRGBO(255, 255, 255, 0.80),
        );
        _paintInsetShadow(
          canvas,
          rect,
          rrect,
          offset: const Offset(0, -2),
          blurSigma: 2.2,
          color: const Color.fromRGBO(0, 0, 0, 0.15),
        );
        _paintInsetShadow(
          canvas,
          rect,
          rrect,
          offset: const Offset(0, -1),
          blurSigma: 1.0,
          color: const Color.fromRGBO(0, 0, 0, 0.10),
        );
        // Inner 1px glossy lip + outer 1px lens border
        _paintBorder(
          canvas,
          rrect.deflate(1.0),
          const Color.fromRGBO(255, 255, 255, 0.20),
          1.0,
        );
        _paintBorder(canvas, rrect, borderColor, 1.0);
        break;

      case WindChimeGlassMaterial.recessed:
        // Inverted top-dark / bottom-light recessed physical trough (doc/02 §2.2 Material C)
        _paintInsetShadow(
          canvas,
          rect,
          rrect,
          offset: const Offset(0, 1.5),
          blurSigma: 2.0,
          color: const Color.fromRGBO(0, 0, 0, 0.16),
        );
        _paintInsetShadow(
          canvas,
          rect,
          rrect,
          offset: const Offset(0, -1),
          blurSigma: 0.8,
          color: const Color.fromRGBO(255, 255, 255, 0.14),
        );
        _paintBorder(canvas, rrect, borderColor, 1.0);
        break;
    }

    canvas.restore();
  }

  void _paintInsetShadow(
    Canvas canvas,
    Rect rect,
    RRect rrect, {
    required Offset offset,
    required double blurSigma,
    required Color color,
  }) {
    final inflate = (blurSigma * 3.0) + 12.0;
    final outerRect = rect.inflate(inflate);
    final shiftedInner = rrect.shift(offset);

    final path = Path()
      ..fillType = PathFillType.evenOdd
      ..addRect(outerRect)
      ..addRRect(shiftedInner);

    final paint = Paint()
      ..color = color
      ..maskFilter = MaskFilter.blur(BlurStyle.normal, blurSigma);

    canvas.drawPath(path, paint);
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
