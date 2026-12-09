import 'dart:ui';

import 'package:material_ui/material_ui.dart';

/// Brand signature color: WindChime Sakura Pink (#F4C6CE, doc/01 §3.1).
const Color kWindChimeSakuraPink = Color(0xFFF4C6CE);

/// Soft warning red for destructive confirmations (clear data, serious migration warnings).
const Color kWindChimeWarningRed = Color(0xFFE85C5C);

/// Optical Design Tokens & O(1) adaptive light/dark cover ThemeExtension (doc/02 §2.1–2.2).
///
/// Wrapped inside `AnimatedTheme(duration: 300ms, curve: Curves.ease)` so cover luminance
/// transitions (`avgLuma > 128`) and accent changes interpolate in O(1) without rebuilding
/// virtualized lists.
@immutable
class WindChimeGlassTheme extends ThemeExtension<WindChimeGlassTheme> {
  const WindChimeGlassTheme({
    required this.accentColor,
    required this.isLightCover,
    required this.blurIntensity,
    required this.buttonHighlightEnabled,
    required this.foregroundColor,
    required this.foregroundStrongColor,
    required this.foregroundMutedColor,
    required this.glassBorderColor,
    required this.lensBorderColor,
    required this.dividerColor,
    required this.activeChipSurfaceColor,
    required this.recessedTrackColor,
    required this.warningColor,
  });

  factory WindChimeGlassTheme.fromState({
    Color accentColor = kWindChimeSakuraPink,
    bool isLightCover = false,
    double blurIntensity = 50.0,
    bool buttonHighlightEnabled = true,
  }) {
    final clampedBlur = blurIntensity.clamp(0.0, 50.0);
    // Readability decision (AGENTS.md / doc/02):
    // Light cover (L > 128) uses rgba(0, 0, 0, 0.55) primary etched foreground;
    // Dark cover (L <= 128) uses luminous frosted white foreground.
    final fg = isLightCover
        ? const Color.fromRGBO(0, 0, 0, 0.55)
        : const Color.fromRGBO(255, 255, 255, 0.72);
    final fgStrong = isLightCover
        ? const Color.fromRGBO(0, 0, 0, 0.62)
        : const Color.fromRGBO(255, 255, 255, 0.88);
    final fgMuted = isLightCover
        ? const Color.fromRGBO(0, 0, 0, 0.38)
        : const Color.fromRGBO(255, 255, 255, 0.50);

    return WindChimeGlassTheme(
      accentColor: accentColor,
      isLightCover: isLightCover,
      blurIntensity: clampedBlur,
      buttonHighlightEnabled: buttonHighlightEnabled,
      foregroundColor: fg,
      foregroundStrongColor: fgStrong,
      foregroundMutedColor: fgMuted,
      glassBorderColor: const Color.fromRGBO(255, 255, 255, 0.30),
      lensBorderColor: const Color.fromRGBO(255, 255, 255, 0.40),
      dividerColor: const Color.fromRGBO(255, 255, 255, 0.25),
      activeChipSurfaceColor: const Color.fromRGBO(255, 255, 255, 0.20),
      recessedTrackColor: const Color.fromRGBO(255, 255, 255, 0.25),
      warningColor: kWindChimeWarningRed,
    );
  }

  /// User-selected or default Sakura Pink (#F4C6CE) accent color.
  final Color accentColor;

  /// True when active album cover BT.601 average luminance > 128.
  final bool isLightCover;

  /// Fullscreen backdrop Gaussian blur sigma in [0, 50].
  final double blurIntensity;

  /// Whether tactile button presses flash `accentColor` on touch down.
  final bool buttonHighlightEnabled;

  final Color foregroundColor;
  final Color foregroundStrongColor;
  final Color foregroundMutedColor;
  final Color glassBorderColor;
  final Color lensBorderColor;
  final Color dividerColor;
  final Color activeChipSurfaceColor;
  final Color recessedTrackColor;
  final Color warningColor;

  /// Soft dusty-sakura accent for small text/specs/CTAs on bright covers (`L > 128`)
  /// keeping legible contrast without turning pastel `#F4C6CE` into harsh red.
  /// Icons, hearts, progress bars, and toggles continue to use pure `accentColor`.
  Color get readableAccentColor {
    if (!isLightCover) return accentColor;
    if (accentColor.computeLuminance() <= 0.48) return accentColor;
    final hsl = HSLColor.fromColor(accentColor);
    return hsl
        .withSaturation((hsl.saturation * 0.72).clamp(0.32, 0.54))
        .withLightness(0.55)
        .toColor();
  }

  /// Material D adaptive frosted glass rule (doc/02 §2.2):
  /// When background blur drops to <= 10px, album artwork details sharpen, so regular
  /// glass capsules automatically enable local 10px `BackdropFilter` for legibility.
  bool get useSecondaryBackdropBlur => blurIntensity <= 10.0;

  /// Soft drop shadow for list cover thumbnails (`0 4px 8px rgba(71,71,71,0.2)`).
  static const List<BoxShadow> coverThumbShadows = [
    BoxShadow(
      color: Color.fromRGBO(71, 71, 71, 0.20),
      offset: Offset(0, 4),
      blurRadius: 8,
    ),
  ];

  /// Elevated outer shadow for floating modals / color picker / confirm sheets
  /// (`BlurStyle.outer` keeps transparent glass interiors crystal clear).
  static const List<BoxShadow> modalShadows = [
    BoxShadow(
      color: Color.fromRGBO(0, 0, 0, 0.22),
      offset: Offset(0, 10),
      blurRadius: 24,
      blurStyle: BlurStyle.outer,
    ),
  ];

  static WindChimeGlassTheme of(BuildContext context) {
    final ext = Theme.of(context).extension<WindChimeGlassTheme>();
    return ext ?? WindChimeGlassTheme.fromState();
  }

  @override
  WindChimeGlassTheme copyWith({
    Color? accentColor,
    bool? isLightCover,
    double? blurIntensity,
    bool? buttonHighlightEnabled,
    Color? foregroundColor,
    Color? foregroundStrongColor,
    Color? foregroundMutedColor,
    Color? glassBorderColor,
    Color? lensBorderColor,
    Color? dividerColor,
    Color? activeChipSurfaceColor,
    Color? recessedTrackColor,
    Color? warningColor,
  }) {
    return WindChimeGlassTheme(
      accentColor: accentColor ?? this.accentColor,
      isLightCover: isLightCover ?? this.isLightCover,
      blurIntensity: blurIntensity ?? this.blurIntensity,
      buttonHighlightEnabled:
          buttonHighlightEnabled ?? this.buttonHighlightEnabled,
      foregroundColor: foregroundColor ?? this.foregroundColor,
      foregroundStrongColor:
          foregroundStrongColor ?? this.foregroundStrongColor,
      foregroundMutedColor: foregroundMutedColor ?? this.foregroundMutedColor,
      glassBorderColor: glassBorderColor ?? this.glassBorderColor,
      lensBorderColor: lensBorderColor ?? this.lensBorderColor,
      dividerColor: dividerColor ?? this.dividerColor,
      activeChipSurfaceColor:
          activeChipSurfaceColor ?? this.activeChipSurfaceColor,
      recessedTrackColor: recessedTrackColor ?? this.recessedTrackColor,
      warningColor: warningColor ?? this.warningColor,
    );
  }

  @override
  WindChimeGlassTheme lerp(
    covariant ThemeExtension<WindChimeGlassTheme>? other,
    double t,
  ) {
    if (other is! WindChimeGlassTheme) return this;
    return WindChimeGlassTheme(
      accentColor: Color.lerp(accentColor, other.accentColor, t) ?? accentColor,
      isLightCover: t < 0.5 ? isLightCover : other.isLightCover,
      blurIntensity: lerpDouble(blurIntensity, other.blurIntensity, t) ??
          blurIntensity,
      buttonHighlightEnabled:
          t < 0.5 ? buttonHighlightEnabled : other.buttonHighlightEnabled,
      foregroundColor:
          Color.lerp(foregroundColor, other.foregroundColor, t) ??
              foregroundColor,
      foregroundStrongColor:
          Color.lerp(foregroundStrongColor, other.foregroundStrongColor, t) ??
              foregroundStrongColor,
      foregroundMutedColor:
          Color.lerp(foregroundMutedColor, other.foregroundMutedColor, t) ??
              foregroundMutedColor,
      glassBorderColor:
          Color.lerp(glassBorderColor, other.glassBorderColor, t) ??
              glassBorderColor,
      lensBorderColor:
          Color.lerp(lensBorderColor, other.lensBorderColor, t) ??
              lensBorderColor,
      dividerColor:
          Color.lerp(dividerColor, other.dividerColor, t) ?? dividerColor,
      activeChipSurfaceColor:
          Color.lerp(activeChipSurfaceColor, other.activeChipSurfaceColor, t) ??
              activeChipSurfaceColor,
      recessedTrackColor:
          Color.lerp(recessedTrackColor, other.recessedTrackColor, t) ??
              recessedTrackColor,
      warningColor:
          Color.lerp(warningColor, other.warningColor, t) ?? warningColor,
    );
  }
}

/// Builds a complete Flutter `ThemeData` embedding [WindChimeGlassTheme] with O(1) transitions.
ThemeData buildWindChimeThemeData(WindChimeGlassTheme glass) {
  final brightness = glass.isLightCover ? Brightness.light : Brightness.dark;
  return ThemeData(
    useMaterial3: true,
    brightness: brightness,
    colorScheme: ColorScheme.fromSeed(
      seedColor: glass.accentColor,
      brightness: brightness,
    ),
    scaffoldBackgroundColor: Colors.transparent,
    splashFactory: NoSplash.splashFactory,
    highlightColor: Colors.transparent,
    splashColor: Colors.transparent,
    textTheme: TextTheme(
      headlineMedium: TextStyle(
        fontSize: 24,
        fontWeight: FontWeight.w700,
        color: glass.foregroundStrongColor,
      ),
      titleLarge: TextStyle(
        fontSize: 18,
        fontWeight: FontWeight.w700,
        color: glass.foregroundStrongColor,
      ),
      titleMedium: TextStyle(
        fontSize: 15,
        fontWeight: FontWeight.w600,
        color: glass.foregroundStrongColor,
      ),
      bodyMedium: TextStyle(
        fontSize: 13.5,
        fontWeight: FontWeight.w500,
        color: glass.foregroundColor,
      ),
      bodySmall: TextStyle(
        fontSize: 12,
        fontWeight: FontWeight.w400,
        color: glass.foregroundMutedColor,
      ),
    ),
    extensions: [glass],
  );
}
