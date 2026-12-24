import 'package:material_ui/material_ui.dart';

/// Four canonical edge-feathering mask presets (doc/02 §2.3 #3).
enum WindChimeFeatherPreset {
  /// Horizontal 30px fade on left & right (player title marquee).
  horizontal30,

  /// Horizontal asymmetric subtle fade (14px left, 24px right) for Library category bar.
  horizontalChoiceBar,

  /// Horizontal 8px fade on left & right (track row title/artist marquee).
  horizontal8,

  /// Vertical 25px fade on top & bottom (virtualized lists & category editor).
  vertical25,

  /// Cylindrical 20% top & bottom fade (3D sleep timer wheel).
  wheelCylinder20,
}

/// Applies soft optical edge feathering so scrollable text/lists never hard-clip.
///
/// Marks descendants with [_WindChimeInsideFeatherMaskScope] so any inner
/// [WindChimeGlassContainer] automatically uses viewport-aligned pre-blurred
/// backdrop painting when `blur <= 10` instead of `BackdropFilter`, preserving
/// BOTH real frosted glass AND intact `ShaderMask` edge fade-out gradients!
class WindChimeFeatherMask extends StatelessWidget {
  const WindChimeFeatherMask({
    super.key,
    required this.preset,
    required this.child,
    this.enabled = true,
  });

  final WindChimeFeatherPreset preset;
  final Widget child;
  final bool enabled;

  static bool isInside(BuildContext context) {
    return context
            .dependOnInheritedWidgetOfExactType<
              _WindChimeInsideFeatherMaskScope
            >() !=
        null;
  }

  @override
  Widget build(BuildContext context) {
    if (!enabled) return child;
    return ShaderMask(
      blendMode: BlendMode.dstIn,
      shaderCallback: (bounds) {
        switch (preset) {
          case WindChimeFeatherPreset.horizontal30:
            final stop = bounds.width > 0
                ? (30.0 / bounds.width).clamp(0.02, 0.25)
                : 0.1;
            return LinearGradient(
              begin: Alignment.centerLeft,
              end: Alignment.centerRight,
              colors: const [
                Colors.transparent,
                Colors.white,
                Colors.white,
                Colors.transparent,
              ],
              stops: [0.0, stop, 1.0 - stop, 1.0],
            ).createShader(bounds);

          case WindChimeFeatherPreset.horizontalChoiceBar:
            final leftStop = bounds.width > 0
                ? (12.0 / bounds.width).clamp(0.015, 0.08)
                : 0.04;
            final rightStop = bounds.width > 0
                ? (22.0 / bounds.width).clamp(0.02, 0.14)
                : 0.07;
            return LinearGradient(
              begin: Alignment.centerLeft,
              end: Alignment.centerRight,
              colors: const [
                Colors.transparent,
                Colors.white,
                Colors.white,
                Colors.transparent,
              ],
              stops: [0.0, leftStop, 1.0 - rightStop, 1.0],
            ).createShader(bounds);

          case WindChimeFeatherPreset.horizontal8:
            final stop = bounds.width > 0
                ? (8.0 / bounds.width).clamp(0.01, 0.15)
                : 0.04;
            return LinearGradient(
              begin: Alignment.centerLeft,
              end: Alignment.centerRight,
              colors: const [
                Colors.transparent,
                Colors.white,
                Colors.white,
                Colors.transparent,
              ],
              stops: [0.0, stop, 1.0 - stop, 1.0],
            ).createShader(bounds);

          case WindChimeFeatherPreset.vertical25:
            final stop = bounds.height > 0
                ? (25.0 / bounds.height).clamp(0.02, 0.18)
                : 0.06;
            return LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: const [
                Colors.transparent,
                Colors.white,
                Colors.white,
                Colors.transparent,
              ],
              stops: [0.0, stop, 1.0 - stop, 1.0],
            ).createShader(bounds);

          case WindChimeFeatherPreset.wheelCylinder20:
            return const LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [
                Colors.transparent,
                Colors.white,
                Colors.white,
                Colors.transparent,
              ],
              stops: [0.0, 0.20, 0.80, 1.0],
            ).createShader(bounds);
        }
      },
      child: _WindChimeInsideFeatherMaskScope(child: child),
    );
  }
}

class _WindChimeInsideFeatherMaskScope extends InheritedWidget {
  const _WindChimeInsideFeatherMaskScope({required super.child});

  @override
  bool updateShouldNotify(covariant _WindChimeInsideFeatherMaskScope oldWidget) =>
      false;
}
