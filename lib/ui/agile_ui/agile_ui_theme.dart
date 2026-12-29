import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:windchime/core/platform/platform_bridge.dart';
import 'package:windchime/ui/fluid_ui/theme/windchime_glass_theme.dart';

/// Exact design tokens faithfully adapted from the user's `angle_ui/css/style.css`
/// blueprint into 100% pure native Flutter (`agile_ui` / 灵动).
abstract final class AgileUiColors {
  static const Color bg = Color(0xFF000000);
  static const Color text = Color(0xFFFFFFFF);
  static const Color textSub = Color(0xFF8E8E93);
  static const Color line = Color.fromRGBO(255, 255, 255, 0.10);
  static const Color surface = Color.fromRGBO(255, 255, 255, 0.08);
  static const Color surfaceActive = Color.fromRGBO(255, 255, 255, 0.16);
  static const Color dockBg = Color(0xFF141414);
  static const Color menuBg = Color(0xFF1C1C1E);
  static const Color sheetBg = Color(0xFF141414);
  static const Color dangerBg = Color.fromRGBO(255, 69, 58, 0.16);
  static const Color dangerText = Color(0xFFFF6B61);
}

/// Exact motion curves from `angle_ui/css/style.css`.
abstract final class AgileUiMotion {
  /// `.page_track`: `0.32s cubic-bezier(0.175, 0.885, 0.32, 1.075)`
  static const Duration pageTrackDuration = Duration(milliseconds: 320);
  static const Curve pageTrackCurve = Cubic(0.175, 0.885, 0.32, 1.075);

  /// Unified master 1-shot open/close choreography so player container, cover,
  /// play/pause icon, and shell recede/blur move in 100% locked sync (`灵动 #4`).
  static const Duration playerOverlayDuration = Duration(milliseconds: 390);
  static const Duration playerOverlayReverse = Duration(milliseconds: 330);
  static const Curve playerMasterOpenCurve = Cubic(0.20, 1.05, 0.32, 1.0);
  static const Curve playerMasterCloseCurve = Cubic(0.24, 1.00, 0.34, 1.0);
}

/// Builds a pure-black expressive Material 3 `ThemeData` for `agile_ui` (灵动),
/// honoring user accent color and live Android system / OEM theme fonts.
ThemeData buildAgileUiThemeData({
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

  return ThemeData(
    useMaterial3: true,
    brightness: Brightness.dark,
    fontFamily: resolvedFontFamily,
    fontFamilyFallback: resolvedFontFallback,
    scaffoldBackgroundColor: AgileUiColors.bg,
    canvasColor: AgileUiColors.bg,
    dividerColor: AgileUiColors.line,
    colorScheme: ColorScheme.dark(
      primary: accentColor,
      onPrimary: onAccent,
      secondary: accentColor,
      onSecondary: onAccent,
      surface: AgileUiColors.bg,
      onSurface: AgileUiColors.text,
      surfaceContainer: AgileUiColors.dockBg,
      surfaceContainerHigh: AgileUiColors.menuBg,
      onSurfaceVariant: AgileUiColors.textSub,
      outline: AgileUiColors.line,
      error: AgileUiColors.dangerText,
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: AgileUiColors.menuBg,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
    ),
    bottomSheetTheme: const BottomSheetThemeData(
      backgroundColor: AgileUiColors.sheetBg,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
    ),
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

/// Cover artwork container matching `angle_ui` `.cover` / `.sheet_cover`:
/// `#232323 -> #101010` diagonal dark gradient + music-note placeholder when absent,
/// smooth opacity fade when loaded, zero `File.existsSync()` on UI thread!
class AgileCoverBox extends StatelessWidget {
  const AgileCoverBox({
    super.key,
    required this.coverPath,
    required this.size,
    required this.borderRadius,
    this.cacheWidth = 256,
    this.placeholderIconSize = 28,
    this.darkenOverlay = 0.0,
    this.shadows,
  });

  final String? coverPath;
  final double size;
  final double borderRadius;
  final int cacheWidth;
  final double placeholderIconSize;
  final double darkenOverlay;
  final List<BoxShadow>? shadows;

  @override
  Widget build(BuildContext context) {
    final path = coverPath;
    final hasPath = path != null && path.isNotEmpty;

    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(borderRadius),
        gradient: const LinearGradient(
          begin: Alignment(-0.7, -0.8),
          end: Alignment(0.7, 0.8),
          colors: [Color(0xFF232323), Color(0xFF101010)],
        ),
        boxShadow: shadows,
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(borderRadius),
        child: Stack(
          fit: StackFit.expand,
          children: [
            Center(
              child: Icon(
                Icons.music_note_rounded,
                size: placeholderIconSize,
                color: Colors.white.withValues(alpha: 0.26),
              ),
            ),
            if (hasPath)
              Image.file(
                File(path),
                width: size,
                height: size,
                fit: BoxFit.cover,
                cacheWidth: cacheWidth,
                gaplessPlayback: true,
                filterQuality: FilterQuality.medium,
                errorBuilder: (_, _, _) => const SizedBox.shrink(),
              ),
            if (darkenOverlay > 0.0)
              ColoredBox(
                color: Colors.black.withValues(alpha: darkenOverlay),
              ),
          ],
        ),
      ),
    );
  }
}

/// Tactile circular icon button matching `angle_ui` `.icon_button` (`42×42`, scale `0.94`).
class AgileIconButton extends StatefulWidget {
  const AgileIconButton({
    super.key,
    required this.icon,
    required this.onTap,
    this.size = 42.0,
    this.iconSize = 22.0,
    this.color = AgileUiColors.text,
    this.semanticLabel,
  });

  final IconData icon;
  final VoidCallback? onTap;
  final double size;
  final double iconSize;
  final Color color;
  final String? semanticLabel;

  @override
  State<AgileIconButton> createState() => _AgileIconButtonState();
}

class _AgileIconButtonState extends State<AgileIconButton> {
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    final child = GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTapDown: widget.onTap == null ? null : (_) => setState(() => _pressed = true),
      onTapUp: widget.onTap == null ? null : (_) => setState(() => _pressed = false),
      onTapCancel: () => setState(() => _pressed = false),
      onTap: widget.onTap,
      child: AnimatedScale(
        scale: _pressed ? 0.92 : 1.0,
        duration: const Duration(milliseconds: 120),
        curve: Curves.easeOut,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 120),
          width: widget.size,
          height: widget.size,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: _pressed ? AgileUiColors.surfaceActive : Colors.transparent,
          ),
          alignment: Alignment.center,
          child: Icon(
            widget.icon,
            size: widget.iconSize,
            color: widget.onTap == null
                ? widget.color.withValues(alpha: 0.35)
                : widget.color,
          ),
        ),
      ),
    );

    if (widget.semanticLabel != null) {
      return Semantics(button: true, label: widget.semanticLabel, child: child);
    }
    return child;
  }
}
