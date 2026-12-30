import 'package:windchime/src/rust/api/dto.dart';

/// Strictly floored `mm:ss` / `h:mm:ss` time formatter
/// (permanently fixes legacy `1:60` bug, doc/06 P2).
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

/// Formats audiophile 3-line right-aligned micro-specs
/// (`sampleRate / bitDepth / bitrate`, doc/01 §2.1).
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
