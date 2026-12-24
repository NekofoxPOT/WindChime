import 'package:material_ui/material_ui.dart';
import 'package:windchime/src/rust/api/dto.dart';

/// Four canonical WindChime jelly physics curves & tactile scale hierarchy (doc/02 §3.1–3.2).
abstract final class WindChimeMotion {
  /// ① Core jelly elastic curve (`cubic-bezier(0.175, 0.885, 0.32, 1.275)`).
  static const Curve jelly = Cubic(0.175, 0.885, 0.32, 1.275);

  /// True velocity-preserving spring matching curve ①.
  static const SpringDescription jellySpring = SpringDescription(
    mass: 1.0,
    stiffness: 320.0,
    damping: 18.0,
  );

  /// ② Snappy tactile press spring (`cubic-bezier(0.34, 1.56, 0.64, 1.0)`).
  static const Curve snappyPress = Cubic(0.34, 1.56, 0.64, 1.0);

  /// True velocity-preserving spring matching curve ②.
  static const SpringDescription snappySpring = SpringDescription(
    mass: 1.0,
    stiffness: 450.0,
    damping: 16.0,
  );

  /// ③ Subtle overshoot curve (`cubic-bezier(0.175, 0.885, 0.32, 1.075)`),
  /// used when shifting the taskbar nav row downward without overflowing clip bounds.
  static const Curve subtleOvershoot = Cubic(0.175, 0.885, 0.32, 1.075);

  /// ④ Graceful deceleration snap-back (`cubic-bezier(0.4, 0, 0.2, 1)`),
  /// used for vinyl 360° upright return before morphing back to rounded square.
  static const Curve gracefulSnap = Curves.fastOutSlowIn;

  /// Distance-normalized liquid-glass slide curve for horizontal multi-card switches:
  /// caps pixel overshoot to a subtle ~10px cushion whether jumping 1 card or 8 cards,
  /// with zero landing velocity (`g'(1) == 0`).
  static Curve boundedSlideCurve(double deltaPages) {
    final pages = deltaPages < 1.0 ? 1.0 : deltaPages;
    final overshoot = (0.028 / pages).clamp(0.004, 0.028);
    return _BoundedOvershootCurve(overshoot);
  }

  /// Scales horizontal multi-card glide duration smoothly with travel distance (`300..420ms`).
  static Duration boundedSlideDuration(double deltaPages) {
    final pages = deltaPages < 1.0 ? 1.0 : deltaPages;
    final ms = (300.0 + (pages - 1.0) * 35.0).round().clamp(300, 420);
    return Duration(milliseconds: ms);
  }

  // Standard durations
  static const Duration fast = Duration(milliseconds: 150);
  static const Duration medium = Duration(milliseconds: 250);
  static const Duration standard = Duration(milliseconds: 300);
  static const Duration backdropFade = Duration(milliseconds: 600);
  static const Duration lensDelay = Duration(milliseconds: 50);

  // Tactile scale hierarchy (doc/02 §3.2)
  static const double scaleContainerPress = 0.95;
  static const double scaleButtonPress = 0.90;
  static const double scaleIconPress = 0.85;
  static const double scaleProgressFocus = 1.05;
  static const double scaleLensFocus = 1.25;

  // Vinyl rotation physics (doc/02 §3.3 #2): 22.5°/s = 16 seconds per full turn
  static const double vinylDegreesPerSecond = 22.5;

  /// Computes the nearest 360° upright snap angle and dynamic return duration (<= 1.0s).
  static ({double snapAngleDeg, Duration duration}) computeVinylSnapBack(
    double currentAngleDeg,
  ) {
    final snapAngle = (currentAngleDeg / 360.0).round() * 360.0;
    final deltaDeg = (snapAngle - currentAngleDeg).abs();
    // duration = |snap - current| / 90 * 0.5s, clamped to [120ms, 1000ms]
    final seconds = (deltaDeg / 90.0 * 0.5).clamp(0.12, 1.0);
    return (
      snapAngleDeg: snapAngle,
      duration: Duration(milliseconds: (seconds * 1000).round()),
    );
  }
}

/// Smooth C¹-continuous overshoot curve (`1 - (1-t)⁵ + overshoot * t⁶(1-t)² / peak`)
/// that peaks gently at `t ≈ 0.75` and settles to 1.0 with zero terminal velocity.
class _BoundedOvershootCurve extends Curve {
  const _BoundedOvershootCurve(this.overshoot);

  final double overshoot;

  // Peak of `t⁶ * (1 - t)²` occurs at t = 0.75 with value 0.75⁶ * 0.25².
  static const double _bumpPeak =
      0.75 * 0.75 * 0.75 * 0.75 * 0.75 * 0.75 * 0.25 * 0.25;

  @override
  double transformInternal(double t) {
    final u = 1.0 - t;
    final eased = 1.0 - u * u * u * u * u;
    if (overshoot <= 0.0) return eased;
    final t2 = t * t;
    final t6 = t2 * t2 * t2;
    final bump = (t6 * u * u) / _bumpPeak;
    return eased + overshoot * bump;
  }
}

/// Strictly floored `mm:ss` / `h:mm:ss` time formatter (permanently fixes legacy `1:60` bug, doc/06 P2).
String formatDurationMs(int ms) {
  if (ms <= 0) return '0:00';
  final totalSeconds = ms ~/ 1000;
  final hours = totalSeconds ~/ 3600;
  final minutes = (totalSeconds % 3600) ~/ 60;
  final seconds = totalSeconds % 60;
  final secStr = seconds.toString().padLeft(2, '0');
  if (hours > 0) {
    final minStr = minutes.toString().padLeft(2, '0');
    return '$hours:$minStr:$secStr';
  }
  return '$minutes:$secStr';
}

/// Formats audiophile 3-line right-aligned micro-specs (`sampleRate / bitDepth / bitrate`, doc/01 §2.1).
class AudioSpecLines {
  const AudioSpecLines({
    required this.line1,
    required this.line2,
    required this.line3,
  });

  final String line1;
  final String line2;
  final String line3;
}

AudioSpecLines formatAudioSpecLines({
  required int sampleRateHz,
  required int bitDepth,
  required int bitrateBps,
  required QualityBadgeDto badge,
}) {
  final String srLabel;
  if (badge == QualityBadgeDto.dsd) {
    if (sampleRateHz >= 11_000_000) {
      srLabel = 'DSD256';
    } else if (sampleRateHz >= 5_600_000) {
      srLabel = 'DSD128';
    } else {
      srLabel = 'DSD64';
    }
  } else if (sampleRateHz <= 0) {
    srLabel = '--';
  } else if (sampleRateHz % 1000 == 0) {
    srLabel = '${sampleRateHz ~/ 1000}khz';
  } else {
    srLabel = '${(sampleRateHz / 1000.0).toStringAsFixed(1)}khz';
  }

  final String bitLabel = bitDepth > 0
      ? '${bitDepth}bit'
      : (badge == QualityBadgeDto.dsd ? '1bit' : '--');

  final String rateLabel = bitrateBps > 0
      ? '${(bitrateBps / 1000.0).toStringAsFixed(1)}kbps'
      : '--';

  return AudioSpecLines(line1: srLabel, line2: bitLabel, line3: rateLabel);
}
