import 'package:material_ui/material_ui.dart';
import 'package:windchime/app/theme/windchime_motion.dart';

/// Play / Pause Dual-Icon Horizontal Slide Morph with `+2.5%` Play triangle optical
/// centroid shift (doc/02 §3.3 #3).
class WindChimePlayPauseMorphIcon extends StatelessWidget {
  const WindChimePlayPauseMorphIcon({
    super.key,
    required this.isPlaying,
    required this.color,
    this.size = 28.0,
  });

  final bool isPlaying;
  final Color color;
  final double size;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: size,
      height: size,
      child: ClipRect(
        child: TweenAnimationBuilder<double>(
          tween: Tween<double>(end: isPlaying ? 1.0 : 0.0),
          duration: WindChimeMotion.standard,
          curve: WindChimeMotion.jelly,
          builder: (context, t, _) {
            // Play sits at +2.5% optical centroid offset; slides left out while Pause slides in.
            final playDx = (size * 0.025) - (t * size * 1.15);
            final pauseDx = (1.0 - t) * size * 1.15;

            return Stack(
              alignment: Alignment.center,
              children: [
                Transform.translate(
                  offset: Offset(playDx, 0),
                  child: Opacity(
                    opacity: (1.0 - t * 1.3).clamp(0.0, 1.0),
                    child: Icon(
                      Icons.play_arrow_rounded,
                      size: size,
                      color: color,
                    ),
                  ),
                ),
                Transform.translate(
                  offset: Offset(pauseDx, 0),
                  child: Opacity(
                    opacity: ((t - 0.15) * 1.3).clamp(0.0, 1.0),
                    child: Icon(
                      Icons.pause_rounded,
                      size: size,
                      color: color,
                    ),
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}
