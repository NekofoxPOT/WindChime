import 'package:material_ui/material_ui.dart';
import 'package:windchime/ui/fluid_ui/theme/windchime_glass_theme.dart';
import 'package:windchime/ui/fluid_ui/theme/windchime_motion.dart';
import 'package:windchime/ui/fluid_ui/widgets/glass_container.dart';

/// 1:1 original `files_detail..css:172-204` & `ui_setting.css:107-144` Liquid Glass Toggle:
/// - `52×28` recessed groove track (`border-radius: 14px`) with smooth `300ms ease`
///   background color transition (`rgba(255,255,255,0.25)` <-> pure `active_color`).
/// - `24×24` circular glass bead knob sliding `left: 2 <-> 26` with `300ms jelly` overshoot.
class WindChimeGlassToggle extends StatelessWidget {
  const WindChimeGlassToggle({
    super.key,
    required this.value,
    required this.onChanged,
    this.width = 52,
    this.height = 28,
  });

  final bool value;
  final ValueChanged<bool>? onChanged;
  final double width;
  final double height;

  @override
  Widget build(BuildContext context) {
    final glass = WindChimeGlassTheme.of(context);
    final double thumbSize = height - 4.0;
    final double travel = (width - thumbSize - 4.0).clamp(0.0, width);
    final Color trackColor =
        value ? glass.accentColor : glass.recessedTrackColor;

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onChanged == null ? null : () => onChanged!(!value),
      child: ConstrainedBox(
        constraints: const BoxConstraints(minWidth: 48, minHeight: 44),
        child: Center(
          widthFactor: 1.0,
          heightFactor: 1.0,
          child: RepaintBoundary(
            child: WindChimeGlassContainer(
              width: width,
              height: height,
              material: WindChimeGlassMaterial.recessed,
              borderRadius: BorderRadius.circular(height / 2),
              surfaceTint: Colors.transparent,
              child: AnimatedContainer(
                duration: WindChimeMotion.standard,
                curve: Curves.ease,
                decoration: BoxDecoration(
                  color: trackColor,
                  borderRadius: BorderRadius.circular(height / 2),
                ),
                child: Stack(
                  children: [
                    AnimatedPositioned(
                      duration: WindChimeMotion.standard,
                      curve: WindChimeMotion.jelly,
                      top: 2.0,
                      left: value ? 2.0 + travel : 2.0,
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(thumbSize / 2),
                          boxShadow: const [
                            BoxShadow(
                              color: Color.fromRGBO(0, 0, 0, 0.15),
                              offset: Offset(0, 1),
                              blurRadius: 4,
                              blurStyle: BlurStyle.outer,
                            ),
                          ],
                        ),
                        child: WindChimeGlassContainer(
                          width: thumbSize,
                          height: thumbSize,
                          material: WindChimeGlassMaterial.standard,
                          borderRadius: BorderRadius.circular(thumbSize / 2),
                          surfaceTint: const Color.fromRGBO(255, 255, 255, 0.28),
                          child: const SizedBox.shrink(),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
