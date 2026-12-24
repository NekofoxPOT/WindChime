import 'package:material_ui/material_ui.dart';
import 'package:windchime/ui/fluid_ui/theme/windchime_motion.dart';
import 'package:windchime/ui/fluid_ui/widgets/windchime_icons.dart';

/// 1:1 Play / Pause Dual-Icon Horizontal Slide Morph reproducing `player_controller.css:39-57`:
///
/// A `250%`-wide horizontal strip containing `[Play, Pause]` with `spaceBetween` inside
/// a `0.5 D × 0.5 D` box with **NO inner `ClipRect`** — clipping happens strictly at the
/// outer circular `D × D` button rim, so hidden icons rest completely outside the circle
/// (`+2.5%` / `-60%`) and jelly overshoot never gets chopped mid-button!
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
      child: TweenAnimationBuilder<double>(
        tween: Tween<double>(end: isPlaying ? 1.0 : 0.0),
        duration: WindChimeMotion.standard,
        curve: WindChimeMotion.jelly,
        builder: (context, t, _) {
          // Exact CSS math (`player_controller.css:45-57`):
          // Paused (t=0): translateX(+2.5% of 2.5*size) = +0.0625 * size (Play optical centroid)
          // Playing (t=1): translateX(-60% of 2.5*size) = -1.50 * size (Pause dead-center)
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
    );
  }
}

/// 1:1 Mini-Bar Play / Pause Slide-Out-Right Morph reproducing `musicbar.css:45-63`:
/// `25×25px` icon centered vertically (`top: 12.5`), resting at `right: 12.5` and
/// sliding off-edge to `right: -50` clipped by the outer `.music_bar`.
class WindChimeMiniPlayPauseIcon extends StatelessWidget {
  const WindChimeMiniPlayPauseIcon({
    super.key,
    required this.isPlaying,
    required this.color,
    this.size = 25.0,
  });

  final bool isPlaying;
  final Color color;
  final double size;

  @override
  Widget build(BuildContext context) {
    final topPad = (50.0 - size) * 0.5;
    return SizedBox(
      width: 50,
      height: 50,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          AnimatedPositioned(
            duration: WindChimeMotion.standard,
            curve: WindChimeMotion.jelly,
            right: isPlaying ? -50.0 : 12.5,
            top: topPad,
            child: WindChimeIcon(
              WindChimeIconData.play,
              size: size,
              color: color,
            ),
          ),
          AnimatedPositioned(
            duration: WindChimeMotion.standard,
            curve: WindChimeMotion.jelly,
            right: isPlaying ? 12.5 : -50.0,
            top: topPad,
            child: WindChimeIcon(
              WindChimeIconData.pause,
              size: size,
              color: color,
            ),
          ),
        ],
      ),
    );
  }
}
