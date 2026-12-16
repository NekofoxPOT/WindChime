import 'dart:io';

import 'package:flutter/services.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

/// HarmonyOS (ohos) `PathProviderPlatform` implementation.
///
/// The upstream `path_provider` federated plugin has no ohos implementation, so this
/// adapter resolves the app sandbox directories through the native platform channel
/// exposed by `EntryAbility.ets` (`ohos.filesDir` / `ohos.cacheDir`).
class OhosPathProvider extends PathProviderPlatform {
  OhosPathProvider({MethodChannel? channel})
    : _channel = channel ?? const MethodChannel(_kChannelName);

  static const String _kChannelName = 'com.nekofox.windchime/platform';

  final MethodChannel _channel;

  /// Installs this implementation when running on HarmonyOS.
  static void registerIfNeeded() {
    if (Platform.operatingSystem != 'ohos') return;
    if (PathProviderPlatform.instance is OhosPathProvider) return;
    PathProviderPlatform.instance = OhosPathProvider();
  }

  @override
  Future<String?> getApplicationSupportPath() =>
      _channel.invokeMethod<String>('getFilesDir');

  @override
  Future<String?> getApplicationDocumentsPath() =>
      _channel.invokeMethod<String>('getFilesDir');

  @override
  Future<String?> getTemporaryPath() =>
      _channel.invokeMethod<String>('getCacheDir');

  @override
  Future<String?> getApplicationCachePath() =>
      _channel.invokeMethod<String>('getCacheDir');
}
