import 'package:windchime/src/rust/api/dto.dart';

/// Pure O(log N) lookup for the active synced lyric row at [positionMs].
///
/// Returns `-1` when [lines] is empty, unsynced, or before the very first timestamp.
int findActiveLyricIndex(List<LyricLineDto> lines, int positionMs) {
  if (lines.isEmpty || lines.first.timeMs == null) return -1;
  int lo = 0;
  int hi = lines.length - 1;
  int ans = -1;
  while (lo <= hi) {
    final mid = (lo + hi) >> 1;
    final ts = lines[mid].timeMs?.toInt();
    if (ts == null) {
      hi = mid - 1;
      continue;
    }
    if (ts <= positionMs) {
      ans = mid;
      lo = mid + 1;
    } else {
      hi = mid - 1;
    }
  }
  return ans;
}
