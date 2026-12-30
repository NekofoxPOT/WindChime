import 'package:material_ui/material_ui.dart';
import 'package:windchime/src/rust/api/dto.dart';

/// Brand signature color: WindChime Sakura Pink (#F4C6CE, doc/01 §3.1).
const Color kWindChimeSakuraPink = Color(0xFFF4C6CE);

/// Soft warning red for destructive confirmations (e.g. reset app data).
const Color kWindChimeWarningRed = Color(0xFFE85C5C);

/// Resolves the effective accent color when a theme's "Auto-accent from cover"
/// preference is enabled (D17/D20).
///
/// Strictly falls back to [userAccent] whenever [accentFromCover] is disabled,
/// the active track uses the default `CD.png` artwork ([hasCustomCover] == false),
/// [palette] is null, or the artwork is near-grayscale (`saturation < 0.12`).
Color resolveCoverAutoAccentColor({
  required Color userAccent,
  required bool accentFromCover,
  required bool hasCustomCover,
  required CoverPaletteDto? palette,
  required bool isLightCover,
}) {
  if (!accentFromCover || !hasCustomCover || palette == null) {
    return userAccent;
  }
  final candidates = <Color>[
    Color(palette.primaryColorArgb),
    for (final argb in palette.dominantColorsArgb) Color(argb),
  ];
  Color best = Color(palette.primaryColorArgb);
  double bestSat = -1.0;
  for (final c in candidates) {
    final hsl = HSLColor.fromColor(c);
    if (hsl.saturation > bestSat) {
      bestSat = hsl.saturation;
      best = c;
    }
  }
  if (bestSat < 0.12) {
    return userAccent;
  }
  final hsl = HSLColor.fromColor(best);
  final clampedLightness = isLightCover
      ? hsl.lightness.clamp(0.36, 0.64)
      : hsl.lightness.clamp(0.54, 0.80);
  return hsl.withLightness(clampedLightness).toColor();
}
