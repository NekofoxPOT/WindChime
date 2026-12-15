import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';

/// Platform permission status snapshot (Android API 31+ / graceful desktop defaults).
class PlatformPermissions {
  const PlatformPermissions({
    required this.audio,
    required this.notifications,
    required this.allFiles,
  });

  final bool audio;
  final bool notifications;
  final bool allFiles;

  static const PlatformPermissions desktopDefault = PlatformPermissions(
    audio: true,
    notifications: true,
    allFiles: true,
  );
}

/// Hardware media volume step snapshot (0..max, typically 0..15 on Android).
class HardwareVolumeSnapshot {
  const HardwareVolumeSnapshot({required this.current, required this.max});

  final int current;
  final int max;

  double get ratio => max <= 0 ? 0.0 : (current / max).clamp(0.0, 1.0);
}

/// Suggested local music directory candidate returned by Android host.
class SuggestedMusicDir {
  const SuggestedMusicDir({
    required this.path,
    required this.displayName,
    required this.kind,
    required this.exists,
  });

  final String path;
  final String displayName;
  final String kind;
  final bool exists;
}

/// Discrete OS media control / audio-focus command emitted from Android MediaSession.
class MediaHostCommand {
  const MediaHostCommand({
    required this.command,
    this.positionMs,
    this.volume,
    this.reason,
  });

  final String command;
  final int? positionMs;
  final double? volume;
  final String? reason;
}

/// Thin platform MethodChannel bridge connecting Flutter/Rust with Android
/// `WindChimePlaybackService`, hardware volume keys, storage permissions, and SAF folder picking.
///
/// On non-Android platforms (Windows dev target / widget tests), every call degrades safely.
class WindChimePlatformBridge {
  WindChimePlatformBridge._();

  static final WindChimePlatformBridge instance = WindChimePlatformBridge._();

  static const MethodChannel _channel = MethodChannel(
    'com.nekofox.windchime/platform',
  );

  final StreamController<MediaHostCommand> _mediaCommandController =
      StreamController<MediaHostCommand>.broadcast();
  final StreamController<HardwareVolumeSnapshot> _hardwareVolumeController =
      StreamController<HardwareVolumeSnapshot>.broadcast();

  bool _attached = false;

  bool get isAndroidHost {
    try {
      return Platform.isAndroid;
    } catch (_) {
      return false;
    }
  }

  Stream<MediaHostCommand> get mediaCommands => _mediaCommandController.stream;

  Stream<HardwareVolumeSnapshot> get hardwareVolumeChanges =>
      _hardwareVolumeController.stream;

  void attach() {
    if (_attached) return;
    _attached = true;
    _channel.setMethodCallHandler(_handleIncomingCall);
  }

  Future<dynamic> _handleIncomingCall(MethodCall call) async {
    final args = (call.arguments as Map?)?.cast<String, dynamic>() ?? const {};
    switch (call.method) {
      case 'onMediaCommand':
        final cmd = args['command'] as String? ?? '';
        if (cmd.isNotEmpty) {
          _mediaCommandController.add(
            MediaHostCommand(
              command: cmd,
              positionMs: (args['positionMs'] as num?)?.toInt(),
              volume: (args['volume'] as num?)?.toDouble(),
              reason: args['reason'] as String?,
            ),
          );
        }
        break;
      case 'onHardwareVolumeChanged':
        final current = (args['current'] as num?)?.toInt() ?? 0;
        final max = (args['max'] as num?)?.toInt() ?? 15;
        _hardwareVolumeController.add(
          HardwareVolumeSnapshot(current: current, max: max),
        );
        break;
    }
  }

  /// Syncs discrete track / play-state / seek transitions to Android Foreground Service.
  ///
  /// NEVER call this on 200ms position ticks — only pass `reason`:
  /// `"track"`, `"state"`, `"favorite"`, `"seek"`, or `"stop"`.
  Future<void> syncMediaState({
    required int trackId,
    required String title,
    required String artist,
    required String album,
    required String coverPath,
    required int durationMs,
    required int positionMs,
    required bool isPlaying,
    required bool isFavorite,
    required String reason,
  }) async {
    if (!isAndroidHost) return;
    try {
      await _channel.invokeMethod<void>('syncMediaState', {
        'trackId': trackId,
        'title': title,
        'artist': artist,
        'album': album,
        'coverPath': coverPath,
        'durationMs': durationMs,
        'positionMs': positionMs,
        'isPlaying': isPlaying,
        'isFavorite': isFavorite,
        'reason': reason,
      });
    } on MissingPluginException {
      // Safe no-op in headless/test environments
    }
  }

  Future<int> getNotificationRebuildCount() async {
    if (!isAndroidHost) return 0;
    try {
      final res = await _channel.invokeMapMethod<String, dynamic>(
        'getMediaServiceDiagnostics',
      );
      return (res?['notificationRebuildCount'] as num?)?.toInt() ?? 0;
    } on MissingPluginException {
      return 0;
    }
  }

  Future<HardwareVolumeSnapshot> setHardwareVolumeObservation(
    bool enabled,
  ) async {
    if (!isAndroidHost) {
      return const HardwareVolumeSnapshot(current: 12, max: 15);
    }
    try {
      final res = await _channel.invokeMapMethod<String, dynamic>(
        'setHardwareVolumeObservation',
        {'enabled': enabled},
      );
      return HardwareVolumeSnapshot(
        current: (res?['current'] as num?)?.toInt() ?? 12,
        max: (res?['max'] as num?)?.toInt() ?? 15,
      );
    } on MissingPluginException {
      return const HardwareVolumeSnapshot(current: 12, max: 15);
    }
  }

  Future<HardwareVolumeSnapshot> getSystemVolume() async {
    if (!isAndroidHost) {
      return const HardwareVolumeSnapshot(current: 12, max: 15);
    }
    try {
      final res = await _channel.invokeMapMethod<String, dynamic>(
        'getSystemVolume',
      );
      return HardwareVolumeSnapshot(
        current: (res?['current'] as num?)?.toInt() ?? 12,
        max: (res?['max'] as num?)?.toInt() ?? 15,
      );
    } on MissingPluginException {
      return const HardwareVolumeSnapshot(current: 12, max: 15);
    }
  }

  Future<HardwareVolumeSnapshot> setSystemVolume(int level) async {
    if (!isAndroidHost) {
      return HardwareVolumeSnapshot(current: level.clamp(0, 15), max: 15);
    }
    try {
      final res = await _channel.invokeMapMethod<String, dynamic>(
        'setSystemVolume',
        {'level': level},
      );
      return HardwareVolumeSnapshot(
        current: (res?['current'] as num?)?.toInt() ?? level,
        max: (res?['max'] as num?)?.toInt() ?? 15,
      );
    } on MissingPluginException {
      return HardwareVolumeSnapshot(current: level.clamp(0, 15), max: 15);
    }
  }

  Future<PlatformPermissions> checkPermissions() async {
    if (!isAndroidHost) return PlatformPermissions.desktopDefault;
    try {
      final res = await _channel.invokeMapMethod<String, dynamic>(
        'checkPermissions',
      );
      return _parsePermissions(res);
    } on MissingPluginException {
      return PlatformPermissions.desktopDefault;
    }
  }

  Future<PlatformPermissions> requestAudioPermissions() async {
    if (!isAndroidHost) return PlatformPermissions.desktopDefault;
    try {
      final res = await _channel.invokeMapMethod<String, dynamic>(
        'requestAudioPermissions',
      );
      return _parsePermissions(res);
    } on MissingPluginException {
      return PlatformPermissions.desktopDefault;
    }
  }

  Future<PlatformPermissions> requestAllFilesAccess() async {
    if (!isAndroidHost) return PlatformPermissions.desktopDefault;
    try {
      final res = await _channel.invokeMapMethod<String, dynamic>(
        'requestAllFilesAccess',
      );
      return _parsePermissions(res);
    } on MissingPluginException {
      return PlatformPermissions.desktopDefault;
    }
  }

  Future<String?> pickDirectory() async {
    if (!isAndroidHost) return null;
    try {
      return await _channel.invokeMethod<String>('pickDirectory');
    } on MissingPluginException {
      return null;
    }
  }

  Future<List<SuggestedMusicDir>> getSuggestedMusicDirs() async {
    if (!isAndroidHost) return const [];
    try {
      final raw = await _channel.invokeListMethod<dynamic>(
        'getSuggestedMusicDirs',
      );
      if (raw == null) return const [];
      return raw.whereType<Map>().map((entry) {
        final map = entry.cast<String, dynamic>();
        return SuggestedMusicDir(
          path: map['path'] as String? ?? '',
          displayName: map['displayName'] as String? ?? '',
          kind: map['kind'] as String? ?? 'user_folder',
          exists: map['exists'] == 'true',
        );
      }).toList();
    } on MissingPluginException {
      return const [];
    }
  }

  Future<void> moveToBackground() async {
    if (!isAndroidHost) return;
    try {
      await _channel.invokeMethod<void>('moveToBackground');
    } on MissingPluginException {
      // Safe no-op
    }
  }

  /// Opens an external URL or Android deep link (e.g. QQ group / GitHub repo) with optional web fallback.
  Future<bool> openExternalUrl(String url, {String? fallbackUrl}) async {
    if (!isAndroidHost) return false;
    try {
      final opened = await _channel.invokeMethod<bool>('openExternalUrl', {
        'url': url,
        'fallbackUrl': fallbackUrl,
      });
      return opened == true;
    } on MissingPluginException {
      return false;
    }
  }

  PlatformPermissions _parsePermissions(Map<String, dynamic>? map) {
    return PlatformPermissions(
      audio: map?['audio'] as bool? ?? false,
      notifications: map?['notifications'] as bool? ?? false,
      allFiles: map?['allFiles'] as bool? ?? false,
    );
  }
}
