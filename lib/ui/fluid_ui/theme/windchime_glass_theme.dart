import 'dart:ui';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:windchime/core/platform/platform_bridge.dart';
import 'package:windchime/core/state/windchime_state.dart';
import 'package:windchime/core/theme/windchime_brand_colors.dart';
import 'package:windchime/core/ui_host/windchime_ui_mode.dart';

export 'package:windchime/core/theme/windchime_brand_colors.dart';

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
    this.isHighContrastCover = false,
    this.adaptiveTextShadows = const [],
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
    bool isHighContrastCover = false,
    double blurIntensity = 50.0,
    bool buttonHighlightEnabled = true,
  }) {
    final clampedBlur = blurIntensity.clamp(0.0, 50.0);
    // Clean etched liquid-glass foreground tokens (no artificial white/black text halo).
    final fg = isLightCover
        ? const Color.fromRGBO(0, 0, 0, 0.55)
        : const Color.fromRGBO(255, 255, 255, 0.72);
    final fgStrong = isLightCover
        ? const Color.fromRGBO(0, 0, 0, 0.62)
        : const Color.fromRGBO(255, 255, 255, 0.88);
    final fgMuted = isLightCover
        ? const Color.fromRGBO(0, 0, 0, 0.38)
        : const Color.fromRGBO(255, 255, 255, 0.50);
    const shadows = <Shadow>[];

    return WindChimeGlassTheme(
      accentColor: accentColor,
      isLightCover: isLightCover,
      isHighContrastCover: isHighContrastCover,
      adaptiveTextShadows: shadows,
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

  /// True when active album cover resolves to light background (dark text).
  final bool isLightCover;

  /// True when cover luminance variance / top-bottom split is high (D17).
  final bool isHighContrastCover;

  /// Subtle opposing micro-halo text shadows applied on high-contrast artwork.
  final List<Shadow> adaptiveTextShadows;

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

  /// Unified global highlight accent color (D13): matches original `glass_ui` where
  /// Queue current track, Taskbar active icon, progress bar, favorite heart, active tab,
  /// and toggles all share the exact same pure `active_color` (`#F4C6CE` default).
  Color get readableAccentColor => accentColor;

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
    bool? isHighContrastCover,
    List<Shadow>? adaptiveTextShadows,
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
      isHighContrastCover: isHighContrastCover ?? this.isHighContrastCover,
      adaptiveTextShadows: adaptiveTextShadows ?? this.adaptiveTextShadows,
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
      isHighContrastCover:
          t < 0.5 ? isHighContrastCover : other.isHighContrastCover,
      adaptiveTextShadows:
          t < 0.5 ? adaptiveTextShadows : other.adaptiveTextShadows,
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

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is WindChimeGlassTheme &&
        other.accentColor == accentColor &&
        other.isLightCover == isLightCover &&
        other.isHighContrastCover == isHighContrastCover &&
        other.blurIntensity == blurIntensity &&
        other.buttonHighlightEnabled == buttonHighlightEnabled &&
        other.foregroundColor == foregroundColor &&
        other.foregroundStrongColor == foregroundStrongColor &&
        other.foregroundMutedColor == foregroundMutedColor &&
        other.glassBorderColor == glassBorderColor &&
        other.lensBorderColor == lensBorderColor &&
        other.dividerColor == dividerColor &&
        other.activeChipSurfaceColor == activeChipSurfaceColor &&
        other.recessedTrackColor == recessedTrackColor &&
        other.warningColor == warningColor &&
        other.adaptiveTextShadows.length == adaptiveTextShadows.length;
  }

  @override
  int get hashCode => Object.hash(
    accentColor,
    isLightCover,
    isHighContrastCover,
    blurIntensity,
    buttonHighlightEnabled,
    foregroundColor,
    foregroundStrongColor,
    foregroundMutedColor,
    warningColor,
    adaptiveTextShadows.length,
  );
}

/// Derived O(1) Liquid Glass theme scoped exclusively to `fluid_ui` preferences (D20)
/// combined with active cover luminance (D17 high-contrast WCAG engine + cover auto-accent).
final windChimeGlassThemeProvider = Provider<WindChimeGlassTheme>((ref) {
  final themePrefs = ref.watch(
    uiPrefsProvider.select((s) {
      final fluid = s.prefsFor(WindChimeUiMode.fluid);
      return (
        accentColor: fluid.accentColor,
        accentFromCover: fluid.accentFromCover,
        fontDisplayMode: fluid.fontDisplayMode,
        blurIntensity: fluid.blurIntensity,
        buttonHighlightEnabled: fluid.buttonHighlightEnabled,
      );
    }),
  );
  final autoIsLight = ref.watch(
    playbackProvider.select((s) => s.isLightCover),
  );
  final palette = ref.watch(playbackProvider.select((s) => s.coverPalette));
  final mediumCoverPath = ref.watch(
    playbackProvider.select((s) => s.activeMediumCoverPath),
  );

  final effectiveIsLight = switch (themePrefs.fontDisplayMode) {
    FontDisplayMode.auto => autoIsLight,
    FontDisplayMode.light => false,
    FontDisplayMode.dark => true,
  };
  final isHighContrast =
      themePrefs.fontDisplayMode == FontDisplayMode.auto &&
      (palette?.isHighContrast ?? false);
  final hasCustomCover =
      mediumCoverPath != null && mediumCoverPath.isNotEmpty;
  final effectiveAccent = resolveCoverAutoAccentColor(
    userAccent: themePrefs.accentColor,
    accentFromCover: themePrefs.accentFromCover,
    hasCustomCover: hasCustomCover,
    palette: palette,
    isLightCover: effectiveIsLight,
  );

  return WindChimeGlassTheme.fromState(
    accentColor: effectiveAccent,
    isLightCover: effectiveIsLight,
    isHighContrastCover: isHighContrast,
    blurIntensity: themePrefs.blurIntensity,
    buttonHighlightEnabled: themePrefs.buttonHighlightEnabled,
  );
});

/// Builds a complete Flutter `ThemeData` embedding [WindChimeGlassTheme] with O(1) transitions
/// and system / OEM custom theme font binding (falling back to Android `sans-serif` instead of
/// Material 3's hardcoded `Roboto` so OEM system fonts always take effect).
ThemeData buildWindChimeThemeData(
  WindChimeGlassTheme glass, {
  String? systemFontFamily,
}) {
  final brightness = glass.isLightCover ? Brightness.light : Brightness.dark;
  final shadows =
      glass.adaptiveTextShadows.isNotEmpty ? glass.adaptiveTextShadows : null;
  final bool hasCustomFamily =
      systemFontFamily != null && systemFontFamily.isNotEmpty;
  final String? resolvedFontFamily = hasCustomFamily
      ? systemFontFamily
      : (WindChimePlatformBridge.instance.isAndroidHost ? 'sans-serif' : null);
  final List<String>? resolvedFontFallback = hasCustomFamily
      ? const <String>['sans-serif']
      : null;

  return ThemeData(
    useMaterial3: true,
    brightness: brightness,
    fontFamily: resolvedFontFamily,
    fontFamilyFallback: resolvedFontFallback,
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
        shadows: shadows,
      ),
      titleLarge: TextStyle(
        fontSize: 18,
        fontWeight: FontWeight.w700,
        color: glass.foregroundStrongColor,
        shadows: shadows,
      ),
      titleMedium: TextStyle(
        fontSize: 15,
        fontWeight: FontWeight.w600,
        color: glass.foregroundStrongColor,
        shadows: shadows,
      ),
      bodyMedium: TextStyle(
        fontSize: 13.5,
        fontWeight: FontWeight.w500,
        color: glass.foregroundColor,
        shadows: shadows,
      ),
      bodySmall: TextStyle(
        fontSize: 12,
        fontWeight: FontWeight.w400,
        color: glass.foregroundMutedColor,
        shadows: shadows,
      ),
    ),
    extensions: [glass],
  );
}
