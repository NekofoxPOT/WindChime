import 'package:material_ui/material_ui.dart';
import 'package:windchime/app/theme/windchime_glass_theme.dart';
import 'package:windchime/app/theme/windchime_motion.dart';
import 'package:windchime/app/widgets/glass_container.dart';

/// Floating Liquid Glass Toast capsule displaying WindChime cat-fox kaomoji feedback.
class WindChimeToastOverlay extends StatelessWidget {
  const WindChimeToastOverlay({
    super.key,
    required this.message,
    required this.visible,
  });

  final String? message;
  final bool visible;

  @override
  Widget build(BuildContext context) {
    final glass = WindChimeGlassTheme.of(context);
    final topInset = MediaQuery.paddingOf(context).top;

    return Positioned(
      top: topInset + 18,
      left: 24,
      right: 24,
      child: IgnorePointer(
        child: Center(
          child: AnimatedSlide(
            offset: visible ? Offset.zero : const Offset(0, -0.6),
            duration: WindChimeMotion.medium,
            curve: WindChimeMotion.jelly,
            child: AnimatedOpacity(
              opacity: visible && message != null ? 1.0 : 0.0,
              duration: WindChimeMotion.fast,
              child: WindChimeGlassContainer(
                forceBackdropBlur: true,
                backdropSigma: 12,
                borderRadius: BorderRadius.circular(22),
                padding: const EdgeInsets.symmetric(
                  horizontal: 18,
                  vertical: 10,
                ),
                surfaceTint: glass.isLightCover
                    ? Colors.white.withValues(alpha: 0.35)
                    : Colors.black.withValues(alpha: 0.28),
                child: Text(
                  message ?? '',
                  maxLines: 2,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: glass.foregroundStrongColor,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
