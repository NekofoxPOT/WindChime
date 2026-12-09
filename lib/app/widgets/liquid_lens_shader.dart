import 'dart:async';
import 'dart:ui';

import 'package:material_ui/material_ui.dart';
import 'package:windchime/app/theme/windchime_glass_theme.dart';

/// Impeller GLSL FragmentShader optical sheen & chromatic dispersion overlay for
/// the Material B floating navigation water-drop lens (`doc/02 §4 #2`).
///
/// Degrades gracefully to an empty `SizedBox` if runtime shaders are unavailable
/// (e.g., headless tests or software renderers), while our 9-layer `CustomPainter`
/// underneath guarantees full Liquid Glass fidelity on every device.
class WindChimeLiquidLensShaderOverlay extends StatefulWidget {
  const WindChimeLiquidLensShaderOverlay({
    super.key,
    required this.focused,
    required this.borderRadius,
  });

  final bool focused;
  final BorderRadius borderRadius;

  @override
  State<WindChimeLiquidLensShaderOverlay> createState() =>
      _WindChimeLiquidLensShaderOverlayState();
}

class _WindChimeLiquidLensShaderOverlayState
    extends State<WindChimeLiquidLensShaderOverlay> {
  static FragmentProgram? _cachedProgram;
  static bool _loadAttempted = false;

  FragmentProgram? _program;

  @override
  void initState() {
    super.initState();
    if (_cachedProgram != null) {
      _program = _cachedProgram;
    } else if (!_loadAttempted) {
      _loadAttempted = true;
      unawaited(_loadShader());
    }
  }

  Future<void> _loadShader() async {
    try {
      final prog = await FragmentProgram.fromAsset('shaders/liquid_lens.frag');
      _cachedProgram = prog;
      if (mounted) {
        setState(() => _program = prog);
      }
    } catch (_) {
      // Safe graceful fallback when shader asset is unavailable in test harness
    }
  }

  @override
  Widget build(BuildContext context) {
    final program = _program;
    if (program == null) return const SizedBox.expand();

    final accent = WindChimeGlassTheme.of(context).accentColor;
    return ClipRRect(
      borderRadius: widget.borderRadius,
      child: TweenAnimationBuilder<double>(
        tween: Tween<double>(end: widget.focused ? 1.0 : 0.0),
        duration: const Duration(milliseconds: 180),
        curve: Curves.easeOut,
        builder: (context, focusValue, _) {
          return CustomPaint(
            painter: _LiquidLensShaderPainter(
              program: program,
              focus: focusValue,
              accent: accent,
            ),
            child: const SizedBox.expand(),
          );
        },
      ),
    );
  }
}

class _LiquidLensShaderPainter extends CustomPainter {
  const _LiquidLensShaderPainter({
    required this.program,
    required this.focus,
    required this.accent,
  });

  final FragmentProgram program;
  final double focus;
  final Color accent;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final shader = program.fragmentShader();
    shader
      ..setFloat(0, size.width)
      ..setFloat(1, size.height)
      ..setFloat(2, focus)
      ..setFloat(3, accent.r)
      ..setFloat(4, accent.g)
      ..setFloat(5, accent.b)
      ..setFloat(6, accent.a);

    final paint = Paint()..shader = shader;
    canvas.drawRect(Offset.zero & size, paint);
  }

  @override
  bool shouldRepaint(covariant _LiquidLensShaderPainter oldDelegate) {
    return oldDelegate.focus != focus || oldDelegate.accent != accent;
  }
}
