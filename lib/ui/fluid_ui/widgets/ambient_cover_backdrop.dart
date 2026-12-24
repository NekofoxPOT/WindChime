import 'dart:io';
import 'dart:ui';

import 'package:material_ui/material_ui.dart';
import 'package:windchime/ui/fluid_ui/theme/windchime_motion.dart';

/// Canonical default CD cover artwork reused verbatim from the original project (`CD.png`).
const String kWindChimeDefaultCdAsset = 'assets/images/CD.png';

/// Original Sakura Pink WindChime emblem icon (`icon_round.png`).
const String kWindChimeBrandIconAsset = 'assets/images/icon_round.png';

/// Zero-Base64 album artwork widget reading Rust's BLAKE3-deduplicated WebP cache
/// via native `FileImage`, falling back to the original project's `CD.png` artwork.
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
    final hasFile = path != null && path.isNotEmpty;
    final int decodePx = cacheDimension ?? (size * 2).round().clamp(96, 720);

    Widget defaultCd() => Image.asset(
      kWindChimeDefaultCdAsset,
      width: size,
      height: size,
      fit: fit,
      cacheWidth: decodePx,
      cacheHeight: decodePx,
      gaplessPlayback: true,
    );

    final Widget img = hasFile
        ? Image.file(
            File(path),
            width: size,
            height: size,
            fit: fit,
            cacheWidth: decodePx,
            cacheHeight: decodePx,
            gaplessPlayback: true,
            errorBuilder: (_, _, _) => defaultCd(),
          )
        : defaultCd();

    return ClipRRect(borderRadius: radius, child: img);
  }
}

/// Fullscreen ambient album cover canvas with smooth 600ms cross-fade and configurable
/// Gaussian blur (`0..50px`, doc/02 §2.2 & §4). Falls back to the original `CD.png`
/// just like the reference `glass_ui` body background (`url(taskbar/files/CD.png)`).
class WindChimeAmbientBackdrop extends StatelessWidget {
  const WindChimeAmbientBackdrop({
    super.key,
    required this.coverPath,
    required this.blurIntensity,
    required this.accentColor,
    this.isHighContrastCover = false,
    this.isLightCover = true,
  });

  final String? coverPath;
  final double blurIntensity;
  final Color accentColor;
  final bool isHighContrastCover;
  final bool isLightCover;

  @override
  Widget build(BuildContext context) {
    final sigma = blurIntensity.clamp(0.0, 50.0);
    final path = coverPath;
    final hasFile = path != null && path.isNotEmpty;
    // When blur > 10, decode at 160px (9x fewer pixels, visually identical under heavy blur);
    // when sharp (<= 10), decode crisp 720px matching our native medium WebP cache.
    // Zero synchronous File.existsSync() on UI thread!
    final int decodeWidth = sigma > 10.0 ? 160 : 720;

    Widget defaultBackdrop() => Image.asset(
      kWindChimeDefaultCdAsset,
      key: const ValueKey<String>('default_cd_backdrop'),
      fit: BoxFit.cover,
      width: double.infinity,
      height: double.infinity,
      cacheWidth: decodeWidth,
      gaplessPlayback: true,
    );

    final Widget artwork = hasFile
        ? Image.file(
            File(path),
            key: ValueKey<String>(path),
            fit: BoxFit.cover,
            width: double.infinity,
            height: double.infinity,
            cacheWidth: decodeWidth,
            gaplessPlayback: true,
            errorBuilder: (_, _, _) => defaultBackdrop(),
          )
        : defaultBackdrop();

    Widget layer = AnimatedSwitcher(
      duration: WindChimeMotion.backdropFade,
      switchInCurve: Curves.easeOut,
      switchOutCurve: Curves.easeIn,
      child: artwork,
    );

    // Use `TileMode.clamp` instead of artificial `Transform.scale(1.12)` so blurred edges
    // extend cleanly with zero dark vignette AND sliding blur down to 0 never jumps scale!
    if (sigma > 0.05) {
      final effectiveSigma = sigma * 0.85;
      layer = ImageFiltered(
        imageFilter: ImageFilter.blur(
          sigmaX: effectiveSigma,
          sigmaY: effectiveSigma,
          tileMode: TileMode.clamp,
        ),
        child: layer,
      );
    }

    // RepaintBoundary caches the static blurred backdrop as a GPU texture across 120fps animations!
    // On high-contrast artwork (D17), layer an ultra-subtle adaptive scrim without any Transform.
    return Positioned.fill(
      child: RepaintBoundary(
        child: isHighContrastCover
            ? Stack(
                fit: StackFit.expand,
                children: [
                  layer,
                  IgnorePointer(
                    child: AnimatedContainer(
                      duration: WindChimeMotion.standard,
                      curve: Curves.ease,
                      color: isLightCover
                          ? const Color.fromRGBO(255, 255, 255, 0.14)
                          : const Color.fromRGBO(0, 0, 0, 0.20),
                    ),
                  ),
                ],
              )
            : layer,
      ),
    );
  }
}
