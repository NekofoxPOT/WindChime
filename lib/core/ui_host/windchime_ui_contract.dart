import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:windchime/core/state/windchime_state.dart';
import 'package:windchime/core/ui_host/windchime_ui_mode.dart';
import 'package:windchime/src/rust/api/commands/playback.dart' as rust_pb;
import 'package:windchime/src/rust/api/dto.dart';

/// Contract every built-in native UI (`fluid_ui` / `simple_ui` / `agile_ui`) and future
/// personalized theme host (`web_ui`) must implement (D14).
abstract interface class WindChimeThemeEntry {
  WindChimeUiMode get mode;

  bool get isImplemented;

  bool get supportsGlassBlur;

  bool get supportsAccentCustomization;

  Widget buildRoot(BuildContext context, {required bool autoStartEngine});
}

/// Strongly-typed theme-agnostic bridge contract replacing the legacy HarmonyOS/Android
/// `ark` 44-method stringly-typed WebView JS proxy.
///
/// All future UI themes (including future sandboxed `web_ui` HTML theme packs) talk to
/// Rust core playback, queue, library, lyrics, and settings through this contract.
abstract interface class WindChimeUiBridgeContract {
  Future<void> play();

  Future<void> pause();

  Future<void> togglePlayPause();

  Future<void> nextTrack();

  Future<void> prevTrack();

  Future<void> seekTo(int positionMs);

  Future<void> setPlayMode(PlayModeDto mode);

  Future<void> toggleCurrentFavorite();

  Future<void> setUiMode(WindChimeUiMode mode);

  Future<void> setAccentColor(Color color);

  Future<void> setBlurIntensity(double sigma);
}

/// Default Riverpod-backed implementation of [WindChimeUiBridgeContract].
class RiverpodWindChimeUiBridge implements WindChimeUiBridgeContract {
  const RiverpodWindChimeUiBridge(this._ref);

  final WidgetRef _ref;

  @override
  Future<void> play() => rust_pb.play();

  @override
  Future<void> pause() => rust_pb.pause();

  @override
  Future<void> togglePlayPause() => rust_pb.togglePlayPause();

  @override
  Future<void> nextTrack() {
    _ref.read(playbackProvider.notifier).hintTrackSwitchDirection(1);
    return rust_pb.nextTrack();
  }

  @override
  Future<void> prevTrack() {
    _ref.read(playbackProvider.notifier).hintTrackSwitchDirection(-1);
    return rust_pb.prevTrack();
  }

  @override
  Future<void> seekTo(int positionMs) =>
      _ref.read(engineControllerProvider).seekAndSync(positionMs);

  @override
  Future<void> setPlayMode(PlayModeDto mode) => rust_pb.setPlayMode(mode: mode);

  @override
  Future<void> toggleCurrentFavorite() =>
      _ref.read(engineControllerProvider).toggleCurrentFavorite();

  @override
  Future<void> setUiMode(WindChimeUiMode mode) =>
      _ref.read(uiPrefsProvider.notifier).setUiMode(mode);

  @override
  Future<void> setAccentColor(Color color) =>
      _ref.read(uiPrefsProvider.notifier).setAccentColor(color);

  @override
  Future<void> setBlurIntensity(double sigma) =>
      _ref.read(uiPrefsProvider.notifier).commitBlurIntensity(sigma);
}
