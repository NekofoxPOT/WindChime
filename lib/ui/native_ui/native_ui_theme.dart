import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:windchime/core/platform/platform_bridge.dart';
import 'package:windchime/core/platform/windchime_haptics.dart';
import 'package:windchime/ui/fluid_ui/theme/windchime_glass_theme.dart';

/// Pure-black high-contrast OLED palette & official Android Material 3 theme
/// tokens for `native_ui` (简约).
///
/// Built specifically for legacy and low-end Android devices using standard
/// Material 3 Android widgets: zero `BackdropFilter`, zero `ShaderMask`, zero blur passes.
abstract final class NativeUiColors {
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

/// Builds a lightweight pure-black Material 3 native Android `ThemeData` for `native_ui`,
/// honoring the user's accent color and live Android system / OEM theme font.
ThemeData buildNativeUiThemeData({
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
    primaryContainer: accentColor.withValues(alpha: 0.22),
    onPrimaryContainer: NativeUiColors.textPrimary,
    secondary: accentColor,
    onSecondary: onAccent,
    secondaryContainer: NativeUiColors.surfaceElevated,
    onSecondaryContainer: NativeUiColors.textPrimary,
    surface: NativeUiColors.background,
    onSurface: NativeUiColors.textPrimary,
    surfaceContainerLowest: NativeUiColors.background,
    surfaceContainerLow: NativeUiColors.surface,
    surfaceContainer: NativeUiColors.surface,
    surfaceContainerHigh: NativeUiColors.surfaceElevated,
    surfaceContainerHighest: NativeUiColors.surfaceHighlight,
    onSurfaceVariant: NativeUiColors.textSecondary,
    outline: NativeUiColors.divider,
    outlineVariant: NativeUiColors.divider,
    error: NativeUiColors.danger,
  );

  return ThemeData(
    useMaterial3: true,
    brightness: Brightness.dark,
    colorScheme: colorScheme,
    fontFamily: resolvedFontFamily,
    fontFamilyFallback: resolvedFontFallback,
    scaffoldBackgroundColor: NativeUiColors.background,
    canvasColor: NativeUiColors.background,
    dividerColor: NativeUiColors.divider,
    cardTheme: CardThemeData(
      color: NativeUiColors.surface,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: const BorderSide(color: NativeUiColors.divider, width: 0.8),
      ),
    ),
    appBarTheme: const AppBarTheme(
      backgroundColor: NativeUiColors.background,
      foregroundColor: NativeUiColors.textPrimary,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      scrolledUnderElevation: 0,
      centerTitle: false,
      titleTextStyle: TextStyle(
        fontSize: 19,
        fontWeight: FontWeight.w700,
        color: NativeUiColors.textPrimary,
      ),
    ),
    navigationBarTheme: NavigationBarThemeData(
      backgroundColor: NativeUiColors.surface,
      surfaceTintColor: Colors.transparent,
      indicatorColor: accentColor.withValues(alpha: 0.20),
      height: 64,
      labelBehavior: NavigationDestinationLabelBehavior.alwaysShow,
      iconTheme: WidgetStateProperty.resolveWith((states) {
        final selected = states.contains(WidgetState.selected);
        return IconThemeData(
          size: 22,
          color: selected ? accentColor : NativeUiColors.textSecondary,
        );
      }),
      labelTextStyle: WidgetStateProperty.resolveWith((states) {
        final selected = states.contains(WidgetState.selected);
        return TextStyle(
          fontSize: 11.5,
          fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
          color: selected ? accentColor : NativeUiColors.textSecondary,
        );
      }),
    ),
    sliderTheme: SliderThemeData(
      activeTrackColor: accentColor,
      inactiveTrackColor: NativeUiColors.surfaceHighlight,
      thumbColor: NativeUiColors.textPrimary,
      overlayColor: accentColor.withValues(alpha: 0.16),
      trackHeight: 3.5,
      thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 6.5),
      overlayShape: const RoundSliderOverlayShape(overlayRadius: 14),
    ),
    switchTheme: SwitchThemeData(
      thumbColor: WidgetStateProperty.resolveWith((states) {
        if (states.contains(WidgetState.selected)) return onAccent;
        return NativeUiColors.textSecondary;
      }),
      trackColor: WidgetStateProperty.resolveWith((states) {
        if (states.contains(WidgetState.selected)) return accentColor;
        return NativeUiColors.surfaceElevated;
      }),
      trackOutlineColor: WidgetStateProperty.resolveWith((states) {
        if (states.contains(WidgetState.selected)) return Colors.transparent;
        return NativeUiColors.textMuted;
      }),
      trackOutlineWidth: WidgetStateProperty.all(1.5),
    ),
    chipTheme: ChipThemeData(
      backgroundColor: NativeUiColors.surfaceElevated,
      selectedColor: accentColor.withValues(alpha: 0.22),
      labelStyle: const TextStyle(
        fontSize: 13,
        color: NativeUiColors.textPrimary,
      ),
      side: const BorderSide(color: NativeUiColors.divider, width: 0.8),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: NativeUiColors.surfaceElevated,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      titleTextStyle: const TextStyle(
        fontSize: 17,
        fontWeight: FontWeight.w700,
        color: NativeUiColors.textPrimary,
      ),
      contentTextStyle: const TextStyle(
        fontSize: 14,
        color: NativeUiColors.textSecondary,
      ),
    ),
    bottomSheetTheme: const BottomSheetThemeData(
      backgroundColor: NativeUiColors.surfaceElevated,
      surfaceTintColor: Colors.transparent,
      showDragHandle: true,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
    ),
    listTileTheme: const ListTileThemeData(
      iconColor: NativeUiColors.textSecondary,
      textColor: NativeUiColors.textPrimary,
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

/// Zero-overhead cached artwork widget for `native_ui` (never calls `File.existsSync()` on build!).
class NativeCoverArt extends StatelessWidget {
  const NativeCoverArt({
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
          decoration: const BoxDecoration(color: NativeUiColors.surfaceElevated),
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

/// Formats compact single-line audio spec badge for `native_ui` lists (`44.1kHz · 16bit · FLAC`).
String formatNativeAudioTag({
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

/// Wide-hit interactive right-edge scrollbar inset from the bezel so Android's
/// system edge-back gesture never blocks grabs, and unmounted when hidden so
/// trailing row buttons stay 100% unobstructed at rest (`简约 #4`).
class NativeFastScrollbar extends StatefulWidget {
  const NativeFastScrollbar({
    super.key,
    required this.controller,
    required this.child,
  });

  final ScrollController controller;
  final Widget child;

  @override
  State<NativeFastScrollbar> createState() => _NativeFastScrollbarState();
}

class _NativeFastScrollbarState extends State<NativeFastScrollbar> {
  static const double _minThumbHeight = 54.0;
  static const double _hitWidth = 38.0;
  static const double _edgeInset = 10.0;
  static const double _hitVertPad = 12.0;

  bool _visible = false;
  bool _dragging = false;
  double _pixels = 0.0;
  double _maxScroll = 0.0;
  double _viewport = 0.0;
  double _dragStartOffset = 0.0;
  double _dragAccumDy = 0.0;
  Timer? _hideTimer;

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_onScrollChanged);
    WidgetsBinding.instance.addPostFrameCallback((_) => _syncMetrics());
  }

  @override
  void didUpdateWidget(covariant NativeFastScrollbar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_onScrollChanged);
      widget.controller.addListener(_onScrollChanged);
      WidgetsBinding.instance.addPostFrameCallback((_) => _syncMetrics());
    }
  }

  @override
  void dispose() {
    _hideTimer?.cancel();
    widget.controller.removeListener(_onScrollChanged);
    super.dispose();
  }

  void _syncMetrics() {
    if (!mounted || !widget.controller.hasClients) return;
    final pos = widget.controller.position;
    if (!pos.hasContentDimensions) return;
    if ((pos.pixels - _pixels).abs() > 0.5 ||
        (pos.maxScrollExtent - _maxScroll).abs() > 0.5 ||
        (pos.viewportDimension - _viewport).abs() > 0.5) {
      setState(() {
        _pixels = pos.pixels;
        _maxScroll = pos.maxScrollExtent;
        _viewport = pos.viewportDimension;
      });
    }
  }

  void _onScrollChanged() {
    if (!mounted || !widget.controller.hasClients) return;
    final pos = widget.controller.position;
    if (!pos.hasContentDimensions) return;
    setState(() {
      _pixels = pos.pixels;
      _maxScroll = pos.maxScrollExtent;
      _viewport = pos.viewportDimension;
      if (pos.maxScrollExtent > 1.0) {
        _visible = true;
      }
    });
    _scheduleHide();
  }

  void _scheduleHide() {
    _hideTimer?.cancel();
    if (_dragging) return;
    _hideTimer = Timer(const Duration(milliseconds: 2600), () {
      if (mounted && !_dragging && _visible) {
        setState(() => _visible = false);
      }
    });
  }

  void _onDragStart(DragStartDetails _, double currentPixels) {
    _hideTimer?.cancel();
    WindChimeHaptics.tick();
    setState(() {
      _dragging = true;
      _visible = true;
      _dragStartOffset = currentPixels;
      _dragAccumDy = 0.0;
    });
  }

  void _onDragUpdate(DragUpdateDetails d, double usableTrack, double maxScroll) {
    if (!_dragging || usableTrack <= 0.0 || !widget.controller.hasClients) {
      return;
    }
    _dragAccumDy += d.delta.dy;
    final next = (_dragStartOffset + (_dragAccumDy / usableTrack) * maxScroll)
        .clamp(0.0, maxScroll);
    widget.controller.jumpTo(next);
  }

  void _onDragEnd() {
    if (!mounted) return;
    setState(() => _dragging = false);
    _scheduleHide();
  }

  @override
  Widget build(BuildContext context) {
    final accent = Theme.of(context).colorScheme.primary;

    return NotificationListener<ScrollNotification>(
      onNotification: (n) {
        if (n.metrics.axis != Axis.vertical) return false;
        if (n.metrics.maxScrollExtent > 1.0 &&
            (n is ScrollStartNotification ||
                n is ScrollUpdateNotification ||
                n is ScrollEndNotification)) {
          final nextPx = n.metrics.pixels;
          final nextMax = n.metrics.maxScrollExtent;
          final nextVp = n.metrics.viewportDimension;
          if (!_visible ||
              (nextPx - _pixels).abs() > 0.5 ||
              (nextMax - _maxScroll).abs() > 0.5 ||
              (nextVp - _viewport).abs() > 0.5) {
            setState(() {
              _pixels = nextPx;
              _maxScroll = nextMax;
              _viewport = nextVp;
              _visible = true;
            });
          }
          _scheduleHide();
        }
        return false;
      },
      child: LayoutBuilder(
        builder: (context, constraints) {
          final trackH = constraints.maxHeight;
          final showThumb =
              trackH > 0 && _maxScroll > 1.0 && (_visible || _dragging);
          final double vp = _viewport > 0 ? _viewport : trackH;
          final double thumbH = showThumb
              ? (vp / (_maxScroll + vp) * trackH)
                    .clamp(_minThumbHeight, math.max(_minThumbHeight, trackH * 0.45))
              : _minThumbHeight;
          final double usableTrack = math.max(1.0, trackH - thumbH);
          final double thumbTop = showThumb
              ? (_pixels / _maxScroll).clamp(0.0, 1.0) * usableTrack
              : 0.0;
          final double hitH = math.min(trackH, thumbH + _hitVertPad * 2);
          final double hitTop = (thumbTop - _hitVertPad).clamp(
            0.0,
            math.max(0.0, trackH - hitH),
          );

          return Stack(
            children: [
              widget.child,
              if (showThumb)
                Positioned(
                  right: 0,
                  top: hitTop,
                  width: _hitWidth,
                  height: hitH,
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTapDown: (_) {
                      _hideTimer?.cancel();
                      setState(() => _dragging = true);
                    },
                    onTapUp: (_) => _onDragEnd(),
                    onTapCancel: _onDragEnd,
                    onVerticalDragStart: (d) => _onDragStart(d, _pixels),
                    onVerticalDragUpdate: (d) =>
                        _onDragUpdate(d, usableTrack, _maxScroll),
                    onVerticalDragEnd: (_) => _onDragEnd(),
                    onVerticalDragCancel: _onDragEnd,
                    child: Align(
                      alignment: Alignment.centerRight,
                      child: Padding(
                        padding: EdgeInsets.only(
                          right: _edgeInset,
                          top: math.max(0.0, thumbTop - hitTop),
                          bottom: math.max(
                            0.0,
                            (hitTop + hitH) - (thumbTop + thumbH),
                          ),
                        ),
                        child: AnimatedContainer(
                          duration: const Duration(milliseconds: 140),
                          width: _dragging ? 10.0 : 6.0,
                          height: thumbH,
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(999),
                            color: _dragging
                                ? accent
                                : Colors.white.withValues(alpha: 0.46),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          );
        },
      ),
    );
  }
}
