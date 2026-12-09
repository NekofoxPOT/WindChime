import 'dart:io';
import 'dart:ui';

import 'package:material_ui/material_ui.dart';
import 'package:windchime/app/theme/windchime_glass_theme.dart';
import 'package:windchime/app/theme/windchime_motion.dart';

/// Zero-Base64 album artwork widget reading Rust's BLAKE3-deduplicated WebP cache
/// via native `FileImage`, falling back to a crafted minimalist CD disc placeholder.
class WindChimeCoverImage extends StatelessWidget {
  const WindChimeCoverImage({
    super.key,
    required this.coverPath,
    required this.size,
    this.borderRadius,
    this.fit = BoxFit.cover,
    this.cacheDimension,
  });

  final String? coverPath;
  final double size;
  final BorderRadius? borderRadius;
  final BoxFit fit;
  final int? cacheDimension;

  @override
  Widget build(BuildContext context) {
    final radius = borderRadius ?? BorderRadius.circular(size * 0.25);
    final path = coverPath;
    final hasFile = path != null && path.isNotEmpty && File(path).existsSync();

    Widget img;
    if (hasFile) {
      final int decodePx = cacheDimension ?? (size * 2).round().clamp(96, 720);
      img = Image.file(
        File(path),
        width: size,
        height: size,
        fit: fit,
        cacheWidth: decodePx,
        cacheHeight: decodePx,
        gaplessPlayback: true,
        errorBuilder: (_, _, _) => _DefaultCdPlaceholder(size: size),
      );
    } else {
      img = _DefaultCdPlaceholder(size: size);
    }

    return ClipRRect(borderRadius: radius, child: img);
  }
}

class _DefaultCdPlaceholder extends StatelessWidget {
  const _DefaultCdPlaceholder({required this.size});

  final double size;

  @override
  Widget build(BuildContext context) {
    final glass = WindChimeGlassTheme.of(context);
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            glass.accentColor.withValues(alpha: 0.42),
            const Color(0xFF282633).withValues(alpha: 0.85),
          ],
        ),
      ),
      child: CustomPaint(
        painter: _VinylPlaceholderPainter(accentColor: glass.accentColor),
      ),
    );
  }
}

class _VinylPlaceholderPainter extends CustomPainter {
  const _VinylPlaceholderPainter({required this.accentColor});

  final Color accentColor;

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final r = size.shortestSide * 0.42;

    final groovePaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.0
      ..color = Colors.white.withValues(alpha: 0.16);
    for (final factor in [0.92, 0.76, 0.60, 0.44]) {
      canvas.drawCircle(center, r * factor, groovePaint);
    }

    final labelPaint = Paint()..color = accentColor.withValues(alpha: 0.72);
    canvas.drawCircle(center, r * 0.28, labelPaint);

    final holePaint = Paint()..color = const Color(0xFF1A1822);
    canvas.drawCircle(center, r * 0.09, holePaint);
  }

  @override
  bool shouldRepaint(covariant _VinylPlaceholderPainter oldDelegate) {
    return oldDelegate.accentColor != accentColor;
  }
}

/// Fullscreen ambient album cover canvas with 600ms smooth cross-fade and configurable
/// Gaussian blur (`0..50px`, doc/02 §2.2 & §4).
class WindChimeAmbientBackdrop extends StatelessWidget {
  const WindChimeAmbientBackdrop({
    super.key,
    required this.coverPath,
    required this.blurIntensity,
    required this.accentColor,
  });

  final String? coverPath;
  final double blurIntensity;
  final Color accentColor;

  @override
  Widget build(BuildContext context) {
    final sigma = blurIntensity.clamp(0.0, 50.0);
    final path = coverPath;
    final hasFile = path != null && path.isNotEmpty && File(path).existsSync();

    final Widget artwork = hasFile
        ? Image.file(
            File(path),
            key: ValueKey<String>(path),
            fit: BoxFit.cover,
            width: double.infinity,
            height: double.infinity,
            cacheWidth: 480,
            gaplessPlayback: true,
            errorBuilder: (_, _, _) => _FallbackAmbientGradient(
              key: const ValueKey<String>('fallback'),
              accentColor: accentColor,
            ),
          )
        : _FallbackAmbientGradient(
            key: const ValueKey<String>('fallback'),
            accentColor: accentColor,
          );

    Widget layer = AnimatedSwitcher(
      duration: WindChimeMotion.backdropFade,
      switchInCurve: Curves.easeOut,
      switchOutCurve: Curves.easeIn,
      child: artwork,
    );

    if (sigma > 0.2) {
      layer = ImageFiltered(
        imageFilter: ImageFilter.blur(
          sigmaX: sigma,
          sigmaY: sigma,
          tileMode: TileMode.mirror,
        ),
        child: Transform.scale(scale: 1.08, child: layer),
      );
    }

    return Positioned.fill(
      child: Stack(
        fit: StackFit.expand,
        children: [
          layer,
          // Gentle depth veil ensuring white glass rims stay crisp across extreme covers
          DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [
                  Colors.black.withValues(alpha: 0.10),
                  Colors.black.withValues(alpha: 0.04),
                  Colors.black.withValues(alpha: 0.16),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _FallbackAmbientGradient extends StatelessWidget {
  const _FallbackAmbientGradient({super.key, required this.accentColor});

  final Color accentColor;

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: BoxDecoration(
        gradient: RadialGradient(
          center: const Alignment(-0.35, -0.45),
          radius: 1.35,
          colors: [
            Color.lerp(const Color(0xFF3A2A35), accentColor, 0.32)!,
            const Color(0xFF1F1D2B),
            const Color(0xFF12121A),
          ],
        ),
      ),
    );
  }
}
