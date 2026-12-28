import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';

/// Platform permission status snapshot (Android API 24+ / graceful desktop defaults).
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

/// Runtime host platform capability snapshot (Android SDK level, AAudio & Vibrator support).
class DeviceCapabilities {
  const DeviceCapabilities({
    required this.sdkInt,
    required this.supportsAAudio,
    this.hasAmplitudeControl = false,
  });

  final int sdkInt;
  final bool supportsAAudio;
  final bool hasAmplitudeControl;

  static const DeviceCapabilities desktopDefault = DeviceCapabilities(
    sdkInt: 34,
    supportsAAudio: true,
    hasAmplitudeControl: false,
  );
}

/// Target returned by Android SAF `ACTION_CREATE_DOCUMENT` before writing bytes,
/// optionally carrying the resolved physical parent folder for relative `.m3u` path export.
class SafSaveDocumentTarget {
  const SafSaveDocumentTarget({
    required this.uri,
    this.parentDir,
  });

  final String uri;
  final String? parentDir;
}

/// Decoded gallery photo metadata staged for interactive 1:1 avatar cropping.
class AvatarSourceImage {
  const AvatarSourceImage({
    required this.path,
    required this.width,
    required this.height,
  });

  final String path;
  final int width;
  final int height;
}

/// Honest active hardware output route category reported by Android `AudioManager` (D18).
enum AudioOutputRouteKind {
  speaker('speaker'),
  wired('wired'),
  bluetooth('bluetooth'),
  usbSystem('usb_system'),
  usbExclusiveReserved('usb_exclusive_reserved');

  const AudioOutputRouteKind(this.key);
  final String key;

  static AudioOutputRouteKind fromKey(String? raw) {
    return switch (raw?.trim().toLowerCase()) {
      'wired' => AudioOutputRouteKind.wired,
      'bluetooth' => AudioOutputRouteKind.bluetooth,
      'usb_system' => AudioOutputRouteKind.usbSystem,
      'usb_exclusive_reserved' => AudioOutputRouteKind.usbExclusiveReserved,
      _ => AudioOutputRouteKind.speaker,
    };
  }
}

/// Snapshot of the active physical audio output route, optional Bluetooth codec & supported rates.
class AudioOutputRouteInfo {
  const AudioOutputRouteInfo({
    required this.deviceName,
    required this.kind,
    this.bluetoothCodec = '',
    this.supportedRates = const [],
  });

  final String deviceName;
  final AudioOutputRouteKind kind;
  final String bluetoothCodec;
  final List<int> supportedRates;

  static const AudioOutputRouteInfo desktopDefault = AudioOutputRouteInfo(
    deviceName: 'Speaker',
    kind: AudioOutputRouteKind.speaker,
  );
}

/// Active Android system / OEM custom theme font file metadata reported by the host.
class SystemFontInfo {
  const SystemFontInfo({
    required this.signature,
    required this.paths,
    required this.isCustomThemeFont,
  });

  final String signature;
  final List<String> paths;
  final bool isCustomThemeFont;

  static const SystemFontInfo systemDefault = SystemFontInfo(
    signature: 'default',
    paths: <String>[],
    isCustomThemeFont: false,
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
  final StreamController<AudioOutputRouteInfo> _audioOutputRouteController =
      StreamController<AudioOutputRouteInfo>.broadcast();
  final StreamController<SystemFontInfo> _systemFontController =
      StreamController<SystemFontInfo>.broadcast();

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

  Stream<AudioOutputRouteInfo> get audioOutputRouteChanges =>
      _audioOutputRouteController.stream;

  Stream<SystemFontInfo> get systemFontChanges => _systemFontController.stream;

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
      case 'onAudioOutputRouteChanged':
        _audioOutputRouteController.add(_parseAudioRoute(args));
        break;
      case 'onSystemFontChanged':
        _systemFontController.add(_parseSystemFontInfo(args));
        break;
    }
  }

  SystemFontInfo _parseSystemFontInfo(Map<String, dynamic> map) {
    final signature = (map['signature'] as String?)?.trim() ?? 'default';
    final rawPaths = map['paths'];
    final paths = rawPaths is List
        ? rawPaths
              .whereType<String>()
              .map((p) => p.trim())
              .where((p) => p.isNotEmpty)
              .toList(growable: false)
        : const <String>[];
    final isCustom = (map['isCustomThemeFont'] as bool?) ?? paths.isNotEmpty;
    return SystemFontInfo(
      signature: signature.isNotEmpty ? signature : 'default',
      paths: paths,
      isCustomThemeFont: isCustom && paths.isNotEmpty,
    );
  }

  Future<SystemFontInfo> getSystemFontInfo() async {
    if (!isAndroidHost) return SystemFontInfo.systemDefault;
    try {
      final res = await _channel.invokeMapMethod<String, dynamic>(
        'getSystemFontInfo',
      );
      if (res == null) return SystemFontInfo.systemDefault;
      return _parseSystemFontInfo(res);
    } on MissingPluginException {
      return SystemFontInfo.systemDefault;
    } catch (_) {
      return SystemFontInfo.systemDefault;
    }
  }

  AudioOutputRouteInfo _parseAudioRoute(Map<String, dynamic> map) {
    final name = (map['deviceName'] as String?)?.trim() ?? '';
    final kind = AudioOutputRouteKind.fromKey(map['routeKind'] as String?);
    final codec = (map['bluetoothCodec'] as String?)?.trim() ?? '';
    final rawRates = map['supportedRates'];
    final rates = rawRates is List
        ? rawRates.whereType<num>().map((n) => n.toInt()).toList(growable: false)
        : const <int>[];
    return AudioOutputRouteInfo(
      deviceName: name.isNotEmpty ? name : 'Speaker',
      kind: kind,
      bluetoothCodec: codec,
      supportedRates: rates,
    );
  }

  Future<AudioOutputRouteInfo> getAudioOutputRouteInfo() async {
    if (!isAndroidHost) return AudioOutputRouteInfo.desktopDefault;
    try {
      final res = await _channel.invokeMapMethod<String, dynamic>(
        'getAudioOutputRouteInfo',
      );
      if (res == null) return AudioOutputRouteInfo.desktopDefault;
      return _parseAudioRoute(res);
    } on MissingPluginException {
      return AudioOutputRouteInfo.desktopDefault;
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

  Future<DeviceCapabilities> getDeviceCapabilities() async {
    if (!isAndroidHost) return DeviceCapabilities.desktopDefault;
    try {
      final res = await _channel.invokeMapMethod<String, dynamic>(
        'getDeviceCapabilities',
      );
      final sdkInt = (res?['sdkInt'] as num?)?.toInt() ?? 34;
      final supportsAAudio = res?['supportsAAudio'] as bool? ?? (sdkInt >= 26);
      final hasAmplitudeControl = res?['hasAmplitudeControl'] as bool? ?? false;
      return DeviceCapabilities(
        sdkInt: sdkInt,
        supportsAAudio: supportsAAudio,
        hasAmplitudeControl: hasAmplitudeControl,
      );
    } on MissingPluginException {
      return DeviceCapabilities.desktopDefault;
    }
  }

  /// Triggers an Android native `Vibrator` / `VibrationEffect.createOneShot` pulse.
  ///
  /// `durationMs` is clamped to `5..80` ms and `amplitude` to `1..255`.
  Future<void> triggerHaptic({
    required int durationMs,
    required int amplitude,
  }) async {
    if (!isAndroidHost) return;
    try {
      await _channel.invokeMethod<void>('triggerHaptic', {
        'durationMs': durationMs,
        'amplitude': amplitude,
      });
    } on MissingPluginException {
      // Safe no-op in headless/test environments
    }
  }

  /// Opens the native Android Photo Picker / Gallery and stages an EXIF-oriented source image
  /// (`<= 1600px` max side) for interactive 1:1 cropping in Flutter.
  Future<AvatarSourceImage?> pickAvatarSourceImage() async {
    if (!isAndroidHost) return null;
    try {
      final res = await _channel.invokeMapMethod<String, dynamic>(
        'pickAvatarSourceImage',
      );
      final path = res?['path'] as String?;
      final width = (res?['width'] as num?)?.toInt() ?? 0;
      final height = (res?['height'] as num?)?.toInt() ?? 0;
      if (path == null || path.isEmpty || width <= 0 || height <= 0) {
        return null;
      }
      return AvatarSourceImage(path: path, width: width, height: height);
    } on MissingPluginException {
      return null;
    }
  }

  /// Crops a 1:1 square region (`cropLeft`, `cropTop`, `cropSide` in source image pixels)
  /// from [sourcePath], scales it cleanly to `<= 512×512`, saves it to app-private storage,
  /// and deletes the temporary staging file.
  Future<String?> cropAndSaveAvatar({
    required String sourcePath,
    required int cropLeft,
    required int cropTop,
    required int cropSide,
  }) async {
    if (!isAndroidHost) return null;
    try {
      return await _channel.invokeMethod<String>('cropAndSaveAvatar', {
        'sourcePath': sourcePath,
        'cropLeft': cropLeft,
        'cropTop': cropTop,
        'cropSide': cropSide,
      });
    } on MissingPluginException {
      return null;
    }
  }

  /// Removes a cancelled temporary avatar staging file from cache storage.
  Future<void> discardAvatarSource(String sourcePath) async {
    if (!isAndroidHost || sourcePath.isEmpty) return;
    try {
      await _channel.invokeMethod<void>('discardAvatarSource', {
        'sourcePath': sourcePath,
      });
    } on MissingPluginException {
      // Safe no-op
    }
  }

  /// Removes any saved custom settings avatar image file from app-private storage.
  Future<void> clearAvatarImage() async {
    if (!isAndroidHost) return;
    try {
      await _channel.invokeMethod<void>('clearAvatarImage');
    } on MissingPluginException {
      // Safe no-op
    }
  }

  /// Opens Android's system share sheet for one or more local files via `FileProvider`.
  Future<bool> shareFiles(List<String> paths) async {
    if (!isAndroidHost || paths.isEmpty) return false;
    try {
      return await _channel.invokeMethod<bool>('shareFiles', {
            'paths': paths,
          }) ??
          false;
    } on MissingPluginException {
      return false;
    }
  }

  /// Opens Android SAF `ACTION_CREATE_DOCUMENT` and writes [sourceFilePath] to the user's chosen URI.
  Future<bool> saveDocumentWithSaf({
    required String suggestedName,
    required String mimeType,
    required String sourceFilePath,
  }) async {
    if (!isAndroidHost) return false;
    try {
      return await _channel.invokeMethod<bool>('saveDocumentWithSaf', {
            'suggestedName': suggestedName,
            'mimeType': mimeType,
            'sourceFilePath': sourceFilePath,
          }) ??
          false;
    } on MissingPluginException {
      return false;
    }
  }

  /// Opens Android SAF `ACTION_CREATE_DOCUMENT` and returns the created URI plus
  /// its resolved local parent folder (if on primary/SD external storage) before writing.
  Future<SafSaveDocumentTarget?> pickSaveDocumentTarget({
    required String suggestedName,
    required String mimeType,
  }) async {
    if (!isAndroidHost) return null;
    try {
      final res = await _channel.invokeMapMethod<String, dynamic>(
        'pickSaveDocumentTarget',
        {
          'suggestedName': suggestedName,
          'mimeType': mimeType,
        },
      );
      final uri = (res?['uri'] as String?)?.trim() ?? '';
      if (uri.isEmpty) return null;
      final parentDir = (res?['parentDir'] as String?)?.trim();
      return SafSaveDocumentTarget(
        uri: uri,
        parentDir: (parentDir != null && parentDir.isNotEmpty)
            ? parentDir
            : null,
      );
    } on MissingPluginException {
      return null;
    }
  }

  /// Writes [sourceFilePath] into a SAF document [uri] previously created via [pickSaveDocumentTarget].
  Future<bool> writeFileToSafUri({
    required String uri,
    required String sourceFilePath,
  }) async {
    if (!isAndroidHost || uri.isEmpty || sourceFilePath.isEmpty) return false;
    try {
      return await _channel.invokeMethod<bool>('writeFileToSafUri', {
            'uri': uri,
            'sourceFilePath': sourceFilePath,
          }) ??
          false;
    } on MissingPluginException {
      return false;
    }
  }

  /// Opens Android SAF `ACTION_OPEN_DOCUMENT`, stages the picked document into app cache, and returns its path.
  Future<String?> pickDocumentWithSaf({
    List<String> mimeTypes = const [],
  }) async {
    if (!isAndroidHost) return null;
    try {
      return await _channel.invokeMethod<String>('pickDocumentWithSaf', {
        'mimeTypes': mimeTypes,
      });
    } on MissingPluginException {
      return null;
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
    if (!isAndroidHost) {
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
    if (!isAndroidHost) {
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

  /// Cleanly exits the application process (used immediately after Reset App).
  Future<void> exitApp() async {
    if (!isAndroidHost) return;
    try {
      await _channel.invokeMethod<void>('exitApp');
    } on MissingPluginException {
      // Safe no-op in headless/test environments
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
