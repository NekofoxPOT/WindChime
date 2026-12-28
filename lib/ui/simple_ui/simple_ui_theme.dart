import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:windchime/core/platform/platform_bridge.dart';
import 'package:windchime/ui/fluid_ui/theme/windchime_glass_theme.dart';

/// Pure-black high-contrast OLED palette & zero-blur helpers for `simple_ui` (简约).
///
/// Built specifically for legacy and low-end Android devices:
/// - Zero `BackdropFilter`, zero `ShaderMask`, zero heavy blur passes, zero spinning tickers.
/// - True `#000000` black canvas with crisp `#FFFFFF` typography and user accent tint.
abstract final class SimpleUiColors {
  static const Color background = Color(0xFF000000);
  static const Color surface = Color(0xFF101010);
  static const Color surfaceElevated = Color(0xFF1A1A1A);
  static const Color surfaceHighlight = Color(0xFF242424);
  static const Color divider = Color(0xFF222222);

  static const Color textPrimary = Color(0xFFFFFFFF);
  static const Color textSecondary = Color(0xFFB3B3B3);
  static const Color textMuted = Color(0xFF787878);
  static const Color danger = Color(0xFFE56A78);
}

/// Builds a lightweight pure-black Material 3 native Android `ThemeData` for `simple_ui`,
/// honoring the user's accent color and live Android system / OEM theme font.
ThemeData buildSimpleUiThemeData({
  required Color accentColor,
  String? systemFontFamily,
}) {
  final bool hasCustomFamily =
      systemFontFamily != null && systemFontFamily.isNotEmpty;
  final String? resolvedFontFamily = hasCustomFamily
      ? systemFontFamily
      : (WindChimePlatformBridge.instance.isAndroidHost ? 'sans-serif' : null);
  final List<String>? resolvedFontFallback = hasCustomFamily
      ? const <String>['sans-serif']
      : null;

  final onAccent = accentColor.computeLuminance() > 0.45
      ? const Color(0xFF000000)
      : const Color(0xFFFFFFFF);

  final colorScheme = ColorScheme.dark(
    primary: accentColor,
    onPrimary: onAccent,
    secondary: accentColor,
    onSecondary: onAccent,
    surface: SimpleUiColors.background,
    onSurface: SimpleUiColors.textPrimary,
    surfaceContainerLowest: SimpleUiColors.background,
    surfaceContainerLow: SimpleUiColors.surface,
    surfaceContainer: SimpleUiColors.surface,
    surfaceContainerHigh: SimpleUiColors.surfaceElevated,
    surfaceContainerHighest: SimpleUiColors.surfaceHighlight,
    onSurfaceVariant: SimpleUiColors.textSecondary,
    outline: SimpleUiColors.divider,
    outlineVariant: SimpleUiColors.divider,
    error: SimpleUiColors.danger,
  );

  return ThemeData(
    useMaterial3: true,
    brightness: Brightness.dark,
    colorScheme: colorScheme,
    fontFamily: resolvedFontFamily,
    fontFamilyFallback: resolvedFontFallback,
    scaffoldBackgroundColor: SimpleUiColors.background,
    canvasColor: SimpleUiColors.background,
    dividerColor: SimpleUiColors.divider,
    appBarTheme: const AppBarTheme(
      backgroundColor: SimpleUiColors.background,
      foregroundColor: SimpleUiColors.textPrimary,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      scrolledUnderElevation: 0,
      centerTitle: false,
      titleTextStyle: TextStyle(
        fontSize: 19,
        fontWeight: FontWeight.w700,
        color: SimpleUiColors.textPrimary,
      ),
    ),
    navigationBarTheme: NavigationBarThemeData(
      backgroundColor: SimpleUiColors.surface,
      surfaceTintColor: Colors.transparent,
      indicatorColor: accentColor.withValues(alpha: 0.20),
      height: 64,
      labelBehavior: NavigationDestinationLabelBehavior.alwaysShow,
      iconTheme: WidgetStateProperty.resolveWith((states) {
        final selected = states.contains(WidgetState.selected);
        return IconThemeData(
          size: 22,
          color: selected ? accentColor : SimpleUiColors.textSecondary,
        );
      }),
      labelTextStyle: WidgetStateProperty.resolveWith((states) {
        final selected = states.contains(WidgetState.selected);
        return TextStyle(
          fontSize: 11.5,
          fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
          color: selected ? accentColor : SimpleUiColors.textSecondary,
        );
      }),
    ),
    sliderTheme: SliderThemeData(
      activeTrackColor: accentColor,
      inactiveTrackColor: SimpleUiColors.surfaceHighlight,
      thumbColor: SimpleUiColors.textPrimary,
      overlayColor: accentColor.withValues(alpha: 0.16),
      trackHeight: 3.5,
      thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 6.5),
      overlayShape: const RoundSliderOverlayShape(overlayRadius: 14),
    ),
    switchTheme: SwitchThemeData(
      thumbColor: WidgetStateProperty.resolveWith((states) {
        if (states.contains(WidgetState.selected)) return onAccent;
        return SimpleUiColors.textSecondary;
      }),
      trackColor: WidgetStateProperty.resolveWith((states) {
        if (states.contains(WidgetState.selected)) return accentColor;
        return SimpleUiColors.surfaceHighlight;
      }),
      trackOutlineColor: WidgetStateProperty.all(Colors.transparent),
    ),
    chipTheme: ChipThemeData(
      backgroundColor: SimpleUiColors.surfaceElevated,
      selectedColor: accentColor.withValues(alpha: 0.22),
      labelStyle: const TextStyle(
        fontSize: 13,
        color: SimpleUiColors.textPrimary,
      ),
      side: const BorderSide(color: SimpleUiColors.divider, width: 0.8),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: SimpleUiColors.surfaceElevated,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      titleTextStyle: const TextStyle(
        fontSize: 17,
        fontWeight: FontWeight.w700,
        color: SimpleUiColors.textPrimary,
      ),
      contentTextStyle: const TextStyle(
        fontSize: 14,
        color: SimpleUiColors.textSecondary,
      ),
    ),
    bottomSheetTheme: const BottomSheetThemeData(
      backgroundColor: SimpleUiColors.surfaceElevated,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
      ),
    ),
    listTileTheme: const ListTileThemeData(
      iconColor: SimpleUiColors.textSecondary,
      textColor: SimpleUiColors.textPrimary,
    ),
    // Keep a lightweight WindChimeGlassTheme extension attached so any shared
    // utility calling `WindChimeGlassTheme.of(context)` never falls back wrongly.
    extensions: [
      WindChimeGlassTheme.fromState(
        accentColor: accentColor,
        isLightCover: false,
        blurIntensity: 0.0,
        buttonHighlightEnabled: false,
      ),
    ],
  );
}

/// Zero-overhead cached artwork widget for `simple_ui` (never calls `File.existsSync()` on build!).
class SimpleCoverArt extends StatelessWidget {
  const SimpleCoverArt({
    super.key,
    required this.coverPath,
    required this.size,
    this.borderRadius = 8.0,
    this.cacheWidth = 128,
  });

  final String? coverPath;
  final double size;
  final double borderRadius;
  final int cacheWidth;

  @override
  Widget build(BuildContext context) {
    final path = coverPath;
    final Widget image = (path != null && path.isNotEmpty)
        ? Image.file(
            File(path),
            width: size,
            height: size,
            fit: BoxFit.cover,
            cacheWidth: cacheWidth,
            gaplessPlayback: true,
            filterQuality: FilterQuality.low,
            errorBuilder: (_, _, _) => _fallback(),
          )
        : _fallback();

    return ClipRRect(
      borderRadius: BorderRadius.circular(borderRadius),
      child: SizedBox(
        width: size,
        height: size,
        child: DecoratedBox(
          decoration: const BoxDecoration(color: SimpleUiColors.surfaceElevated),
          child: image,
        ),
      ),
    );
  }

  Widget _fallback() {
    return Image.asset(
      'assets/images/CD.png',
      width: size,
      height: size,
      fit: BoxFit.cover,
      cacheWidth: cacheWidth,
      gaplessPlayback: true,
      filterQuality: FilterQuality.low,
    );
  }
}

/// Formats compact single-line audio spec badge for `simple_ui` lists (`44.1kHz · 16bit · FLAC`).
String formatSimpleAudioTag({
  required int sampleRateHz,
  required int bitDepth,
  required String formatName,
}) {
  final parts = <String>[];
  if (formatName.isNotEmpty) {
    parts.add(formatName.toUpperCase());
  }
  if (sampleRateHz > 0) {
    if (sampleRateHz >= 1000000) {
      parts.add('${(sampleRateHz / 1000000.0).toStringAsFixed(1)}MHz');
    } else {
      final khz = sampleRateHz / 1000.0;
      parts.add(
        khz == khz.roundToDouble()
            ? '${khz.round()}kHz'
            : '${khz.toStringAsFixed(1)}kHz',
      );
    }
  }
  if (bitDepth > 0) {
    parts.add('${bitDepth}bit');
  }
  return parts.join(' · ');
}
