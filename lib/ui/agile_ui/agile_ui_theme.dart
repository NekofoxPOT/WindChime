import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:windchime/core/platform/platform_bridge.dart';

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

/// Exact motion curves from `angle_ui/css/style.css`, unified under lively physical springs.
abstract final class AgileUiMotion {
  /// `.page_track`: lively spring overshoot across root tabs
  static const Duration pageTrackDuration = Duration(milliseconds: 400);
  static const Curve pageTrackCurve = Cubic(0.20, 1.12, 0.34, 1.0);

  /// System-wide elastic curves for cards, pills, sheets, menus & subpages.
  static const Curve springOvershoot = Cubic(0.22, 1.16, 0.36, 1.0);
  static const Curve springSnap = Cubic(0.22, 1.32, 0.36, 1.0);
  static const Duration subPageDuration = Duration(milliseconds: 340);
  static const Curve subPageCurve = Cubic(0.22, 1.10, 0.36, 1.0);
  static const SpringDescription subPageSpring = SpringDescription(
    mass: 1.0,
    stiffness: 360.0,
    damping: 25.0,
  );

  /// Physical springs driving Music Circle <-> Player mask, hero cover/play icon,
  /// AND the underlying Resource Console recede/rebound:
  /// - Open (`ζ ≈ 0.63`): lively elastic bloom on cover & Play icon while mask latches
  ///   monotonically at `1.0` (zero left/top edge pull-back).
  /// - Close (`ζ ≈ 0.67`): crisp touchdown + refined ~5.8% unified shell/dock rebound.
  static const SpringDescription playerOpenSpring = SpringDescription(
    mass: 1.0,
    stiffness: 360.0,
    damping: 23.8,
  );
  static const SpringDescription playerCloseSpring = SpringDescription(
    mass: 1.0,
    stiffness: 360.0,
    damping: 25.5,
  );
  static const Tolerance playerSpringTolerance = Tolerance(
    distance: 0.003,
    velocity: 0.03,
  );

  /// Bouncy expansion/collapse curve for the bottom dock Music Circle <-> Detail Pill.
  static const Duration dockExpandDuration = Duration(milliseconds: 360);
  static const Curve dockExpandCurve = Cubic(0.26, 1.16, 0.40, 1.0);

  /// Physical springs driving dock expand/collapse drag overshoot & rebound.
  static const SpringDescription dockExpandSpring = SpringDescription(
    mass: 1.0,
    stiffness: 380.0,
    damping: 22.0,
  );
  static const Tolerance dockSpringTolerance = Tolerance(
    distance: 0.003,
    velocity: 0.04,
  );

  /// Physical springs driving Music Circle vertical skip-drag return (`ζ ≈ 0.56`)
  /// and horizontal long-drag / side-swap glide return (`ζ ≈ 0.64`) with zero 0ms snap.
  static const SpringDescription dockVertReturnSpring = SpringDescription(
    mass: 1.0,
    stiffness: 420.0,
    damping: 23.0,
  );
  static const SpringDescription dockSwapReturnSpring = SpringDescription(
    mass: 1.0,
    stiffness: 360.0,
    damping: 24.5,
  );
  static const Tolerance dockOffsetTolerance = Tolerance(
    distance: 0.25,
    velocity: 2.0,
  );

  /// Tactile press-down shrink (`Curves.easeOutCubic`, 90ms) + crisp spring release (`ζ ≈ 0.54`)
  /// shared across Dock Circle Mode, Dock Expanded Mode, and Lyrics Mode bottom capsule.
  static const Duration discPressDownDuration = Duration(milliseconds: 90);
  static const double discCirclePressedScale = 0.90;
  static const double discExpandedPressedScale = 0.94;
  static const SpringDescription discPressReleaseSpring = SpringDescription(
    mass: 1.0,
    stiffness: 520.0,
    damping: 24.5,
  );
  static const Tolerance discPressTolerance = Tolerance(
    distance: 0.001,
    velocity: 0.01,
  );

  /// Dedicated Default <-> Lyrics morph (unbounded spring) & top-to-bottom cascade.
  static const Duration lyricsMorphDuration = Duration(milliseconds: 440);
  static const Duration lyricsMorphReverse = Duration(milliseconds: 380);
  static const Curve lyricsMorphCurve = Cubic(0.25, 0.92, 0.30, 1.0);
  static const Curve lyricsCascadeCurve = Cubic(0.16, 1.0, 0.30, 1.0);

  /// Lively physical spring driving both tap-triggered and pull-released Default <-> Lyrics
  /// morphs (`ζ ≈ 0.61`, ~+8.8% overshoot -> tangible downward dock dip & clean upward bloom).
  static const SpringDescription lyricsContinueSpring = SpringDescription(
    mass: 1.0,
    stiffness: 350.0,
    damping: 22.8,
  );
  static const Tolerance lyricsSpringTolerance = Tolerance(
    distance: 0.002,
    velocity: 0.02,
  );

  /// Progress ring emerging smoothly from behind the circular album cover on close landing.
  static const Duration ringRevealDuration = Duration(milliseconds: 260);
  static const Curve ringRevealCurve = Cubic(0.22, 1.18, 0.36, 1.0);
}

/// Shows an Agile modal bottom sheet with a crisp non-lifting rise curve (zero bottom gap)
/// while keeping native interactive drag-to-dismiss intact.
Future<T?> showAgileSpringModalSheet<T>({
  required BuildContext context,
  required WidgetBuilder builder,
  bool isScrollControlled = false,
}) {
  return showModalBottomSheet<T>(
    context: context,
    isScrollControlled: isScrollControlled,
    sheetAnimationStyle: const AnimationStyle(
      duration: Duration(milliseconds: 360),
      reverseDuration: Duration(milliseconds: 240),
      curve: Cubic(0.16, 1.0, 0.30, 1.0),
      reverseCurve: Curves.easeInCubic,
    ),
    builder: builder,
  );
}

/// Zero-lag tactile spring press wrapper using raw [Listener] so it never steals
/// gestures from [ScrollView], [GestureDetector], [InkWell], or [RawGestureDetector].
class AgileSpringPress extends StatefulWidget {
  const AgileSpringPress({
    super.key,
    required this.child,
    this.pressedScale = 0.95,
    this.enabled = true,
  });

  final Widget child;
  final double pressedScale;
  final bool enabled;

  @override
  State<AgileSpringPress> createState() => _AgileSpringPressState();
}

class _AgileSpringPressState extends State<AgileSpringPress> {
  bool _pressed = false;
  Offset? _downPos;

  void _clear() {
    _downPos = null;
    if (_pressed && mounted) {
      setState(() => _pressed = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    // Keep widget tree 100% invariant across `widget.enabled` toggles so child
    // `State` (e.g. Queue drag rows) is NEVER unmounted when `enabled` flips!
    final bool activePressed = widget.enabled && _pressed;
    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: (e) {
        if (!widget.enabled) return;
        final scrollPos = Scrollable.maybeOf(context)?.position;
        if (scrollPos != null && scrollPos.isScrollingNotifier.value) {
          _downPos = null;
          return;
        }
        _downPos = e.position;
        if (!_pressed) setState(() => _pressed = true);
      },
      onPointerMove: (e) {
        final origin = _downPos;
        if (origin != null && (e.position - origin).distance > 8.0) {
          _clear();
        }
      },
      onPointerUp: (_) => _clear(),
      onPointerCancel: (_) => _clear(),
      child: AnimatedScale(
        scale: activePressed ? widget.pressedScale : 1.0,
        duration: activePressed
            ? const Duration(milliseconds: 80)
            : const Duration(milliseconds: 240),
        curve: activePressed ? Curves.easeOut : AgileUiMotion.springSnap,
        child: widget.child,
      ),
    );
  }
}

/// Unified pixel font size mapping so two-finger pinch preview scale and
/// committed layout font size match 1:1 with zero post-release jump.
double agileLyricsFontPx(double prefPt) =>
    (prefPt * 1.15 + 5.0).clamp(14.0, 42.0);

/// Shared geometry calculator guaranteeing the bottom dock's expanded Music Circle
/// and the Lyrics-mode bottom Music Circle share 100% identical width, height, and position.
class AgileDockMetrics {
  const AgileDockMetrics({
    required this.totalDockWidth,
    required this.dockLeftOrigin,
    required this.titleSlotWidth,
    required this.expandedDiscWidth,
    required this.capsuleTop,
  });

  static const double dockHeight = 58.0;
  static const double dockGap = 10.0;
  static const double dockBottomPadding = 14.0;
  static const double maxDockWidth = 520.0;
  static const double horizontalMargin = 12.0;

  final double totalDockWidth;
  final double dockLeftOrigin;
  final double titleSlotWidth;
  final double expandedDiscWidth;
  final double capsuleTop;

  static double titleSlotWidthFor(double totalDockWidth) =>
      ((totalDockWidth * 0.48 - dockHeight) * 0.62).clamp(76.0, 112.0);

  static AgileDockMetrics compute({
    required double screenWidth,
    required double screenHeight,
    required double bottomInset,
  }) {
    final totalW = (screenWidth - horizontalMargin * 2.0).clamp(
      0.0,
      maxDockWidth,
    );
    final dockLeft = (screenWidth - totalW) * 0.5;
    final titleW = titleSlotWidthFor(totalW);
    final expW = dockHeight + titleW;
    final top = screenHeight - bottomInset - dockBottomPadding - dockHeight;
    return AgileDockMetrics(
      totalDockWidth: totalW,
      dockLeftOrigin: dockLeft,
      titleSlotWidth: titleW,
      expandedDiscWidth: expW,
      capsuleTop: top,
    );
  }

  double capsuleLeft({required bool discOnRight, required bool expanded}) {
    final w = expanded ? expandedDiscWidth : dockHeight;
    return discOnRight
        ? (dockLeftOrigin + totalDockWidth - w)
        : dockLeftOrigin;
  }

  Rect circleCapsuleRect({required bool discOnRight}) {
    return Rect.fromLTWH(
      capsuleLeft(discOnRight: discOnRight, expanded: false),
      capsuleTop,
      dockHeight,
      dockHeight,
    );
  }

  Rect circleCoverRect({required bool discOnRight}) {
    return expandedCoverRect(discOnRight: discOnRight);
  }

  Rect expandedCapsuleRect({required bool discOnRight}) {
    return Rect.fromLTWH(
      capsuleLeft(discOnRight: discOnRight, expanded: true),
      capsuleTop,
      expandedDiscWidth,
      dockHeight,
    );
  }

  Rect expandedCoverRect({required bool discOnRight}) {
    final capLeft = capsuleLeft(discOnRight: discOnRight, expanded: true);
    final circleLeft = discOnRight
        ? (capLeft + expandedDiscWidth - 54.0)
        : (capLeft + 4.0);
    return Rect.fromLTWH(circleLeft, capsuleTop + 4.0, 50.0, 50.0);
  }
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
  );
}

/// Cover artwork container matching `angle_ui` `.cover` / `.sheet_cover`:
/// `#232323 -> #101010` diagonal dark gradient + music-note placeholder when absent,
/// smooth opacity fade when loaded, zero `File.existsSync()` on UI thread!
class AgileCoverBox extends StatelessWidget {
  const AgileCoverBox({
    super.key,
    required this.coverPath,
    this.fallbackCoverPath,
    required this.size,
    required this.borderRadius,
    this.cacheWidth = 256,
    this.placeholderIconSize = 28,
    this.darkenOverlay = 0.0,
    this.shadows,
  });

  final String? coverPath;
  final String? fallbackCoverPath;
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
    final fallback = fallbackCoverPath;
    final hasFallback =
        fallback != null && fallback.isNotEmpty && fallback != path;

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
            if (hasFallback)
              Image.file(
                File(fallback),
                width: size,
                height: size,
                fit: BoxFit.cover,
                cacheWidth: 128,
                gaplessPlayback: true,
                filterQuality: FilterQuality.medium,
                errorBuilder: (_, _, _) => const SizedBox.shrink(),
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
        scale: _pressed ? 0.86 : 1.0,
        duration: _pressed
            ? const Duration(milliseconds: 85)
            : const Duration(milliseconds: 240),
        curve: _pressed ? Curves.easeOut : AgileUiMotion.springSnap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 140),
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
