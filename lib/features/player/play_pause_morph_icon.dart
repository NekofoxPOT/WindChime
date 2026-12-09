import 'package:material_ui/material_ui.dart';
import 'package:windchime/app/theme/windchime_motion.dart';
import 'package:windchime/app/widgets/windchime_icons.dart';

/// Play / Pause Dual-Icon Horizontal Slide Morph reproducing `player_controller.css:39-57`:
///
/// A `250%`-wide horizontal strip containing `[Play, Pause]` with `spaceBetween` inside
/// a circular/square clip window, sliding with `300ms` jelly elastic overshoot between
/// `+2.5%` (optical centroid offset for the Play triangle) and `-60%` (Pause dead-center).
class WindChimePlayPauseMorphIcon extends StatelessWidget {
  const WindChimePlayPauseMorphIcon({
    super.key,
    required this.isPlaying,
    required this.color,
    this.size = 32.0,
  });

  final bool isPlaying;
  final Color color;
  final double size;

  @override
  Widget build(BuildContext context) {
    final stripWidth = size * 2.5;

    return SizedBox(
      width: size,
      height: size,
      child: ClipRect(
        child: TweenAnimationBuilder<double>(
          tween: Tween<double>(end: isPlaying ? 1.0 : 0.0),
          duration: WindChimeMotion.standard,
          curve: WindChimeMotion.jelly,
          builder: (context, t, _) {
            // Exact CSS math:
            // Paused (t=0): translateX(+2.5% of 2.5*size) = +0.0625 * size
            // Playing (t=1): translateX(-60% of 2.5*size) = -1.50 * size (brings right icon to x=0)
            final dx = (stripWidth * 0.025) + t * (-stripWidth * 0.625);

            return OverflowBox(
              alignment: Alignment.centerLeft,
              minWidth: stripWidth,
              maxWidth: stripWidth,
              minHeight: size,
              maxHeight: size,
              child: Transform.translate(
                offset: Offset(dx, 0),
                child: SizedBox(
                  width: stripWidth,
                  height: size,
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      WindChimeIcon(
                        WindChimeIconData.play,
                        size: size,
                        color: color,
                      ),
                      WindChimeIcon(
                        WindChimeIconData.pause,
                        size: size,
                        color: color,
                      ),
                    ],
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}

/// Mini-Bar Play / Pause Slide-Out-Right Morph reproducing `musicbar.css:45-63`:
/// Outgoing icon glides right to `+50px` off-edge while incoming icon springs in from the right.
class WindChimeMiniPlayPauseIcon extends StatelessWidget {
  const WindChimeMiniPlayPauseIcon({
    super.key,
    required this.isPlaying,
    required this.color,
    this.size = 22.0,
  });

  final bool isPlaying;
  final Color color;
  final double size;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: 50,
      height: 50,
      child: ClipRect(
        child: Stack(
          alignment: Alignment.center,
          children: [
            AnimatedPositioned(
              duration: WindChimeMotion.standard,
              curve: WindChimeMotion.jelly,
              right: isPlaying ? -50 : 14,
              top: (50 - size) / 2,
              child: WindChimeIcon(
                WindChimeIconData.play,
                size: size,
                color: color,
              ),
            ),
            AnimatedPositioned(
              duration: WindChimeMotion.standard,
              curve: WindChimeMotion.jelly,
              right: isPlaying ? 14 : -50,
              top: (50 - size) / 2,
              child: WindChimeIcon(
                WindChimeIconData.pause,
                size: size,
                color: color,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
