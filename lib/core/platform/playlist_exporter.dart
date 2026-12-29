import 'dart:io';

import 'package:path_provider/path_provider.dart';
import 'package:windchime/core/platform/platform_bridge.dart';
import 'package:windchime/src/rust/api/commands/library.dart' as rust_lib;
import 'package:windchime/src/rust/api/dto.dart';

/// Strictly validates whether [path] has an `.m3u` or `.m3u8` extension.
bool isAllowedM3uPlaylistPath(String path) {
  final lower = path.trim().toLowerCase();
  return lower.endsWith('.m3u') || lower.endsWith('.m3u8');
}

/// Opens Android SAF document picker filtered to `.m3u` / `.m3u8` playlist MIME types.
Future<String?> pickM3uPlaylistDocumentWithSaf() {
  return WindChimePlatformBridge.instance.pickDocumentWithSaf(
    mimeTypes: const <String>[
      'audio/x-mpegurl',
      'audio/mpegurl',
      'application/vnd.apple.mpegurl',
      'application/x-mpegurl',
      'text/plain',
    ],
  );
}

/// Outcome of exporting an internal playlist to a `.m3u` file.
enum PlaylistExportOutcome {
  exported,
  empty,
  cancelled,
}

/// Shared `.m3u` playlist export helper supporting both relative-path and absolute-path modes.
///
/// On Android, opens SAF `ACTION_CREATE_DOCUMENT` with `.m3u` first so the chosen target
/// folder can be resolved before Rust computes relative track paths.
Future<PlaylistExportOutcome> exportInternalPlaylistM3u({
  required PlaylistSummaryDto playlist,
  required bool relativePaths,
}) async {
  if (playlist.trackCount <= 0) {
    return PlaylistExportOutcome.empty;
  }

  final safeName = playlist.name
      .replaceAll(RegExp(r'[\\/:*?"<>|]'), '_')
      .trim();
  final fileStem = safeName.isEmpty ? 'playlist_${playlist.id}' : safeName;
  final suggestedName = '$fileStem.m3u';
  final tmpDir = await getTemporaryDirectory();
  final tmpPath =
      '${tmpDir.path}/export_${playlist.id}_${DateTime.now().millisecondsSinceEpoch}.m3u';

  if (WindChimePlatformBridge.instance.isAndroidHost) {
    final target = await WindChimePlatformBridge.instance
        .pickSaveDocumentTarget(
          suggestedName: suggestedName,
          mimeType: 'audio/x-mpegurl',
        );
    if (target == null) {
      return PlaylistExportOutcome.cancelled;
    }

    try {
      final count = await rust_lib.exportPlaylistM3U(
        playlistId: playlist.id,
        destPath: tmpPath,
        relativePaths: relativePaths,
        baseDir: target.parentDir,
      );
      if (count == 0) {
        return PlaylistExportOutcome.empty;
      }
      final ok = await WindChimePlatformBridge.instance.writeFileToSafUri(
        uri: target.uri,
        sourceFilePath: tmpPath,
      );
      return ok
          ? PlaylistExportOutcome.exported
          : PlaylistExportOutcome.cancelled;
    } finally {
      try {
        final f = File(tmpPath);
        if (await f.exists()) {
          await f.delete();
        }
      } catch (_) {}
    }
  }

  // Non-Android (Windows dev target / tests): export directly to temp `.m3u`.
  final count = await rust_lib.exportPlaylistM3U(
    playlistId: playlist.id,
    destPath: tmpPath,
    relativePaths: relativePaths,
    baseDir: null,
  );
  return count == 0
      ? PlaylistExportOutcome.empty
      : PlaylistExportOutcome.exported;
}
