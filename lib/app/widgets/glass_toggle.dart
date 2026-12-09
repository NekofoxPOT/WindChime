import 'package:material_ui/material_ui.dart';
import 'package:windchime/app/theme/windchime_glass_theme.dart';
import 'package:windchime/app/theme/windchime_motion.dart';
import 'package:windchime/app/widgets/glass_container.dart';

/// Material C recessed glass track + Material A convex glass pearl toggle (doc/02 §2.2).
class WindChimeGlassToggle extends StatelessWidget {
  const WindChimeGlassToggle({
    super.key,
    required this.value,
    required this.onChanged,
    this.width = 52,
    this.height = 30,
  });

  final bool value;
  final ValueChanged<bool>? onChanged;
  final double width;
  final double height;

  @override
  Widget build(BuildContext context) {
    final glass = WindChimeGlassTheme.of(context);
    final thumbSize = height - 6;

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onChanged == null ? null : () => onChanged!(!value),
      child: ConstrainedBox(
        constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
        child: Center(
          child: WindChimeGlassContainer(
            width: width,
            height: height,
            material: WindChimeGlassMaterial.recessed,
            borderRadius: BorderRadius.circular(height / 2),
            surfaceTint: value
                ? glass.accentColor.withValues(alpha: 0.85)
                : glass.recessedTrackColor,
            padding: const EdgeInsets.all(3),
            child: AnimatedAlign(
              alignment: value ? Alignment.centerRight : Alignment.centerLeft,
              duration: WindChimeMotion.standard,
              curve: WindChimeMotion.jelly,
              child: WindChimeGlassContainer(
                width: thumbSize,
                height: thumbSize,
                material: WindChimeGlassMaterial.standard,
                borderRadius: BorderRadius.circular(thumbSize / 2),
                surfaceTint: Colors.white.withValues(alpha: 0.35),
                child: const SizedBox.shrink(),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
