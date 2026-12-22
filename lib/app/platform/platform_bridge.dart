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

/// Hardware media volume step snapshot normalized to authentic discrete device levels
/// (e.g. `0..15` with `stepUnit = 10` on HyperOS/MIUI 150-step ROMs, or `0..15`/`0..30` with `stepUnit = 1`).
class HardwareVolumeSnapshot {
  const HardwareVolumeSnapshot({
    this.min = 0,
    required this.current,
    required this.max,
    this.stepUnit = 1,
  });

  final int min;
  final int current;
  final int max;
  final int stepUnit;

  int get span => (max - min) <= 0 ? 1 : (max - min);

  double get ratio => ((current - min) / span).clamp(0.0, 1.0);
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

  /// True when running inside the HarmonyOS (ohos) Flutter shell.
  bool get isOhosHost {
    try {
      return Platform.operatingSystem == 'ohos';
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
        final min = (args['min'] as num?)?.toInt() ?? 0;
        final current = (args['current'] as num?)?.toInt() ?? min;
        final max = (args['max'] as num?)?.toInt() ?? 15;
        final stepUnit = (args['stepUnit'] as num?)?.toInt() ?? 1;
        _hardwareVolumeController.add(
          HardwareVolumeSnapshot(
            min: min,
            current: current,
            max: max,
            stepUnit: stepUnit,
          ),
        );
        break;
    }
  }

  /// Syncs discrete track / play-state / mode / seek transitions to Android Foreground Service.
  ///
  /// NEVER call this on 200ms position ticks — only pass `reason`:
  /// `"track"`, `"state"`, `"favorite"`, `"mode"`, `"seek"`, or `"stop"`.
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
    String playMode = 'listLoop',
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
        'playMode': playMode,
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
    if (!isAndroidHost && !isOhosHost) {
      return const HardwareVolumeSnapshot(current: 12, max: 15);
    }
    try {
      final res = await _channel.invokeMapMethod<String, dynamic>(
        'setHardwareVolumeObservation',
        {'enabled': enabled},
      );
      return HardwareVolumeSnapshot(
        min: (res?['min'] as num?)?.toInt() ?? 0,
        current: (res?['current'] as num?)?.toInt() ?? 12,
        max: (res?['max'] as num?)?.toInt() ?? 15,
        stepUnit: (res?['stepUnit'] as num?)?.toInt() ?? 1,
      );
    } on MissingPluginException {
      return const HardwareVolumeSnapshot(current: 12, max: 15);
    }
  }

  Future<HardwareVolumeSnapshot> getSystemVolume() async {
    if (!isAndroidHost && !isOhosHost) {
      return const HardwareVolumeSnapshot(current: 12, max: 15);
    }
    try {
      final res = await _channel.invokeMapMethod<String, dynamic>(
        'getSystemVolume',
      );
      return HardwareVolumeSnapshot(
        min: (res?['min'] as num?)?.toInt() ?? 0,
        current: (res?['current'] as num?)?.toInt() ?? 12,
        max: (res?['max'] as num?)?.toInt() ?? 15,
        stepUnit: (res?['stepUnit'] as num?)?.toInt() ?? 1,
      );
    } on MissingPluginException {
      return const HardwareVolumeSnapshot(current: 12, max: 15);
    }
  }

  Future<HardwareVolumeSnapshot> setSystemVolume(int level) async {
    if (!isAndroidHost && !isOhosHost) {
      return HardwareVolumeSnapshot(current: level.clamp(0, 15), max: 15);
    }
    try {
      final res = await _channel.invokeMapMethod<String, dynamic>(
        'setSystemVolume',
        {'level': level},
      );
      return HardwareVolumeSnapshot(
        min: (res?['min'] as num?)?.toInt() ?? 0,
        current: (res?['current'] as num?)?.toInt() ?? level,
        max: (res?['max'] as num?)?.toInt() ?? 15,
        stepUnit: (res?['stepUnit'] as num?)?.toInt() ?? 1,
      );
    } on MissingPluginException {
      return HardwareVolumeSnapshot(current: level.clamp(0, 15), max: 15);
    } on PlatformException {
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

  /// Ensures the public `Download/com.nekofox.windchime` folder exists and returns
  /// its real filesystem path (LinMusic-style readable internal library root).
  Future<String?> ensureDownloadDir() async {
    if (!isOhosHost) return null;
    try {
      return await _channel.invokeMethod<String>('ensureDownloadDir');
    } on MissingPluginException {
      return null;
    } on PlatformException catch (e) {
      return 'ERR:${e.message}';
    }
  }
  /// HarmonyOS audio picker: returns resolved file paths **by reference** (no copy).
  Future<List<String>> pickExternalSongs() async {
    if (!isOhosHost) return const [];
    try {
      final raw = await _channel.invokeListMethod<dynamic>('importSongs');
      if (raw == null) return const [];
      return raw.whereType<String>().toList(growable: false);
    } on MissingPluginException {
      return const [];
    }
  }

  /// Mounts/unmounts an off-screen `AVVolumePanel` so the system volume panel
  /// stays hidden while the app's own volume capsule is open.
  Future<void> setVolumePanelVisible(bool visible) async {
    if (!isOhosHost) return;
    try {
      await _channel.invokeMethod<void>('setVolumePanelVisible', {
        'visible': visible,
      });
    } on MissingPluginException {
      // Safe no-op
    }
  }

  /// HarmonyOS native haptic click.
  Future<void> vibrate() async {
    if (!isOhosHost) return;
    try {
      await _channel.invokeMethod<void>('vibrate');
    } on MissingPluginException {
      // Safe no-op
    }
  }

  /// HarmonyOS photo picker: saves the chosen image as the local avatar and returns
  /// its sandbox path (`filesDir/avatar.img`), or an empty string when cancelled.
  Future<String?> pickAvatar() async {
    if (!isOhosHost) return null;
    try {
      return await _channel.invokeMethod<String>('pickAvatar');
    } on MissingPluginException {
      return null;
    }
  }

  /// Uses the HarmonyOS native `promptAction.showToast` instead of the Flutter overlay.
  Future<void> showNativeToast(String message) async {
    if (!isOhosHost) return;
    try {
      await _channel.invokeMethod<void>('showToast', {'message': message});
    } on MissingPluginException {
      // Safe no-op
    }
  }

  /// Cleanly exits the application process (used immediately after Reset App).
  Future<void> exitApp() async {
    if (!isAndroidHost && !isOhosHost) return;
    try {
      await _channel.invokeMethod<void>('exitApp');
    } on MissingPluginException {
      // Safe no-op in headless/test environments
    }
  }

  /// Opens an external URL or Android deep link (e.g. QQ group / GitHub repo) with optional web fallback.
  Future<bool> openExternalUrl(String url, {String? fallbackUrl}) async {
    if (!isAndroidHost && !isOhosHost) return false;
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
