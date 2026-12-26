import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:windchime/app/platform/lyrics_lrc_formatter.dart';
import 'package:windchime/src/rust/api/dto.dart';

TrackLyricsDto _makeLyrics({
  required bool isSynced,
  required List<LyricLineDto> lines,
  LyricsSourceKindDto activeSource = LyricsSourceKindDto.embedded,
}) {
  return TrackLyricsDto(
    trackId: 1,
    activeSource: activeSource,
    hasEmbedded: activeSource == LyricsSourceKindDto.embedded,
    hasLrcFile: activeSource == LyricsSourceKindDto.lrcFile,
    isSynced: isSynced,
    lines: lines,
  );
}

void main() {
  group('formatSimpleLrcForSystem', () {
    test('returns empty for null, empty, and unsynced lyrics', () {
      expect(formatSimpleLrcForSystem(null), '');
      expect(
        formatSimpleLrcForSystem(_makeLyrics(isSynced: true, lines: const [])),
        '',
      );
      expect(
        formatSimpleLrcForSystem(
          _makeLyrics(
            isSynced: false,
            lines: const [LyricLineDto(timeMs: null, text: 'plain line')],
          ),
        ),
        '',
      );
      expect(
        formatSimpleLrcForSystem(
          _makeLyrics(
            isSynced: true,
            lines: const [LyricLineDto(timeMs: null, text: 'no timestamp')],
          ),
        ),
        '',
      );
    });

    test('formats standard synced lines with CRLF endings', () {
      final out = formatSimpleLrcForSystem(
        _makeLyrics(
          isSynced: true,
          lines: [
            LyricLineDto(timeMs: BigInt.from(0), text: '前奏'),
            LyricLineDto(timeMs: BigInt.from(12340), text: '第一句歌词'),
            LyricLineDto(timeMs: BigInt.from(65000), text: '第二句歌词'),
          ],
        ),
      );
      expect(
        out,
        '[00:00.00]前奏\r\n'
        '[00:12.34]第一句歌词\r\n'
        '[01:05.00]第二句歌词\r\n',
      );
    });

    test('deduplicates sub-10ms colliding timestamps strictly ascending', () {
      final out = formatSimpleLrcForSystem(
        _makeLyrics(
          isSynced: true,
          lines: [
            LyricLineDto(timeMs: BigInt.from(12341), text: 'line A'),
            LyricLineDto(timeMs: BigInt.from(12344), text: 'line B'),
            LyricLineDto(timeMs: BigInt.from(12344), text: 'line C'),
          ],
        ),
      );
      expect(
        out,
        '[00:12.34]line A\r\n'
        '[00:12.35]line B\r\n'
        '[00:12.36]line C\r\n',
      );
    });

    test('flattens embedded newlines and skips blank lines', () {
      final out = formatSimpleLrcForSystem(
        _makeLyrics(
          isSynced: true,
          lines: [
            LyricLineDto(timeMs: BigInt.from(1000), text: '   \r\n  '),
            LyricLineDto(
              timeMs: BigInt.from(2000),
              text: 'hello\r\nworld\nagain\ragain',
            ),
          ],
        ),
      );
      expect(out, '[00:02.00]hello world again again\r\n');
    });

    test('formats timestamps over 60 minutes cleanly', () {
      final out = formatSimpleLrcForSystem(
        _makeLyrics(
          isSynced: true,
          lines: [
            LyricLineDto(timeMs: BigInt.from(3665000), text: 'over an hour'),
          ],
        ),
      );
      expect(out, '[61:05.00]over an hour\r\n');
    });

    test('truncates long CJK lyrics strictly within UTF-8 byte cap without splitting lines', () {
      final lines = List<LyricLineDto>.generate(
        60,
        (i) => LyricLineDto(
          timeMs: BigInt.from(i * 1000),
          text: '这是一句测试中文歌词内容$i',
        ),
      );
      const cap = 512;
      final out = formatSimpleLrcForSystem(
        _makeLyrics(isSynced: true, lines: lines),
        maxUtf8Bytes: cap,
      );
      expect(out.isNotEmpty, isTrue);
      expect(utf8.encode(out).length, lessThanOrEqualTo(cap));
      expect(out.endsWith('\r\n'), isTrue);
      final rows = out.split('\r\n').where((r) => r.isNotEmpty).toList();
      for (final row in rows) {
        expect(RegExp(r'^\[\d{2,}:\d{2}\.\d{2}\]').hasMatch(row), isTrue);
      }
      // Verify at least one more line would have exceeded cap
      final nextIdx = rows.length;
      expect(nextIdx, lessThan(lines.length));
    });
  });
}
