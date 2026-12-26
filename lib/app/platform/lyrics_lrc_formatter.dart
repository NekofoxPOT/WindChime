import 'dart:convert';

import 'package:windchime/src/rust/api/dto.dart';

/// Safe UTF-8 byte ceiling below HarmonyOS AVSession's 40,960-byte hard limit
/// for `AVMetadata.lyric`.
const int kHarmonyAvSessionMaxLyricBytes = 40000;

/// Serializes synced [TrackLyricsDto] rows into strict HarmonyOS Simple LRC format:
/// `[MM:SS.CC]text\r\n`.
///
/// Guarantees:
/// - Returns `''` when [lyrics] is null, unsynced, or has no valid timestamped lines.
/// - Strictly ascending timestamps (deduplicates sub-10ms collisions because
///   HarmonyOS AVSession docs warn duplicate timestamps can fail parsing).
/// - Collapses embedded CR/LF inside a lyric line to spaces so no orphan lines occur.
/// - Never exceeds [maxUtf8Bytes] measured in UTF-8 bytes (never truncates mid-line).
String formatSimpleLrcForSystem(
  TrackLyricsDto? lyrics, {
  int maxUtf8Bytes = kHarmonyAvSessionMaxLyricBytes,
}) {
  if (lyrics == null || !lyrics.isSynced || lyrics.lines.isEmpty || maxUtf8Bytes <= 0) {
    return '';
  }

  final buffer = StringBuffer();
  var lastCentis = -1;
  var usedBytes = 0;

  for (final line in lyrics.lines) {
    final rawTimeMs = line.timeMs;
    if (rawTimeMs == null) continue;

    final sanitized = line.text
        .replaceAll('\r\n', ' ')
        .replaceAll('\r', ' ')
        .replaceAll('\n', ' ')
        .trim();
    if (sanitized.isEmpty) continue;

    final timeMs = rawTimeMs.toInt();
    var centis = timeMs <= 0 ? 0 : (timeMs + 5) ~/ 10;
    if (centis <= lastCentis) {
      centis = lastCentis + 1;
    }
    lastCentis = centis;

    final mm = (centis ~/ 6000).toString().padLeft(2, '0');
    final ss = ((centis ~/ 100) % 60).toString().padLeft(2, '0');
    final cc = (centis % 100).toString().padLeft(2, '0');
    final row = '[$mm:$ss.$cc]$sanitized\r\n';
    final rowBytes = utf8.encode(row).length;
    if (usedBytes + rowBytes > maxUtf8Bytes) {
      break;
    }
    buffer.write(row);
    usedBytes += rowBytes;
  }

  return buffer.toString();
}
