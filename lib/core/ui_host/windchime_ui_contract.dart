import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:windchime/core/platform/windchime_haptics.dart';
import 'package:windchime/core/state/windchime_state.dart';
import 'package:windchime/core/ui_host/windchime_ui_mode.dart';
import 'package:windchime/src/rust/api/commands/playback.dart' as rust_pb;
import 'package:windchime/src/rust/api/dto.dart';

/// Immutable theme resolution output returned by [WindChimeThemeEntry.buildTheme].
///
/// Decouples `WindChimeApp` from concrete theme packages so adding a new theme
/// never requires touching root app routing or Material theme branching (D21).
@immutable
class WindChimeResolvedTheme {
  const WindChimeResolvedTheme({
    required this.themeData,
    required this.animationDuration,
  });

  final ThemeData themeData;
  final Duration animationDuration;
}

/// Contract every built-in native UI (`fluid_ui` / `native_ui` / `agile_ui`) and future
/// personalized theme host (`web_ui`) must implement (D14 / D21).
abstract interface class WindChimeThemeEntry {
  WindChimeUiMode get mode;

  bool get isImplemented;

  bool get supportsGlassBlur;

  bool get supportsAccentCustomization;

  /// Whether this theme owns a custom Settings header avatar (D20: `fluid_ui` only).
  bool get supportsAvatar;

  /// Canonical root tab index landed on when switching into this theme
  /// (e.g. `ShellPageIndex.player` for Fluid/Native, `ShellPageIndex.queue` for Agile).
  int get defaultHomePage;

  /// Builds this theme's [ThemeData] & animated transition duration from Riverpod state.
  WindChimeResolvedTheme buildTheme(
    WidgetRef ref, {
    required String? systemFontFamily,
  });

  Widget buildRoot(BuildContext context, {required bool autoStartEngine});
}

/// Immutable snapshot of global hardware haptic motor tuning state shared across
/// all WindChime themes through [WindChimeHapticTuner] and [WindChimeUiBridgeContract].
@immutable
class WindChimeHapticTuningSnapshot {
  const WindChimeHapticTuningSnapshot({
    required this.enabled,
    required this.strength,
    required this.hasAmplitudeControl,
  });

  final bool enabled;
  final double strength;
  final bool hasAmplitudeControl;

  double get minStrength => WindChimeHaptics.minStrength;
  double get maxStrength => WindChimeHaptics.maxStrength;

  /// Clamped display percentage in `[10..100]`.
  int get strengthPercent => (strength * 100).round().clamp(10, 100);

  /// Normalized fill ratio in `[0.0..1.0]` across `[minStrength..maxStrength]`.
  double get normalizedFill =>
      ((strength - WindChimeHaptics.minStrength) /
              (WindChimeHaptics.maxStrength - WindChimeHaptics.minStrength))
          .clamp(0.0, 1.0);
}

/// Theme-agnostic tuning interface for adjusting WindChime's global haptic engine (D20).
///
/// Any theme (Fluid, Agile, Native, or future pluggable themes) invokes this unified
/// interface instead of duplicating snapping, throttling, or persistence logic.
abstract interface class WindChimeHapticTuningInterface {
  Future<void> setHapticEnabled(bool enabled);

  /// Updates live haptic strength (snapped to 1% increments) and triggers a
  /// throttled tactile preview whenever crossing a 5% bucket boundary.
  void previewHapticStrength(double strength);

  /// Persists the final haptic strength to SQLite `app_kv`.
  Future<void> commitHapticStrength(
    double strength, {
    bool playConfirmTap = false,
  });

  /// Fires a standardized preview pulse using current motor settings.
  void previewHapticPulse([
    WindChimeHapticPattern pattern = WindChimeHapticPattern.tap,
  ]);
}

/// Strongly-typed theme-agnostic bridge contract replacing the legacy HarmonyOS/Android
/// `ark` 44-method stringly-typed WebView JS proxy (D14 / D21).
///
/// All UI themes (including future pluggable native themes or sandboxed `web_ui` packs)
/// interact with Rust core playback, queue, per-theme UI prefs, and global haptic tuning
/// exclusively through this contract.
abstract interface class WindChimeUiBridgeContract
    implements WindChimeHapticTuningInterface {
  // ---- Playback Engine ----
  Future<void> play();

  Future<void> pause();

  Future<void> togglePlayPause();

  Future<void> nextTrack();

  Future<void> prevTrack();

  Future<void> seekTo(int positionMs);

  Future<void> setVolume(double volume);

  Future<void> setPlayMode(PlayModeDto mode);

  Future<void> toggleCurrentFavorite();

  // ---- Queue Engine ----
  Future<void> shuffleCurrentQueue();

  Future<void> setQueueShuffleLock(bool enabled);

  // ---- Theme Host & Theme-Scoped UI Preferences (D20) ----
  Future<void> setUiMode(WindChimeUiMode mode);

  ThemeUiPrefs readThemePrefs([WindChimeUiMode? mode]);

  Future<void> setAccentColor(Color color, {WindChimeUiMode? targetMode});

  Future<void> setAccentFromCover(bool enabled, {WindChimeUiMode? targetMode});

  Future<void> setBlurIntensity(double sigma, {WindChimeUiMode? targetMode});

  Future<void> setLyricsFontSize(double size, {WindChimeUiMode? targetMode});

  // ---- Global Haptic Tuning Snapshot ----
  WindChimeHapticTuningSnapshot readHapticTuning();
}

/// Default Riverpod-backed implementation of [WindChimeUiBridgeContract].
class RiverpodWindChimeUiBridge implements WindChimeUiBridgeContract {
  RiverpodWindChimeUiBridge(this._ref);

  final WidgetRef _ref;
  int _lastHapticBucket = -1;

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
  Future<void> setVolume(double volume) =>
      rust_pb.setVolume(volume: volume.clamp(0.0, 1.0));

  @override
  Future<void> setPlayMode(PlayModeDto mode) => rust_pb.setPlayMode(mode: mode);

  @override
  Future<void> toggleCurrentFavorite() =>
      _ref.read(engineControllerProvider).toggleCurrentFavorite();

  @override
  Future<void> shuffleCurrentQueue() => rust_pb.shuffleQueue();

  @override
  Future<void> setQueueShuffleLock(bool enabled) =>
      _ref.read(uiPrefsProvider.notifier).setQueueShuffleLock(enabled);

  @override
  Future<void> setUiMode(WindChimeUiMode mode) =>
      _ref.read(uiPrefsProvider.notifier).setUiMode(mode);

  @override
  ThemeUiPrefs readThemePrefs([WindChimeUiMode? mode]) {
    final prefs = _ref.read(uiPrefsProvider);
    return mode == null ? prefs.activeThemePrefs : prefs.prefsFor(mode);
  }

  @override
  Future<void> setAccentColor(Color color, {WindChimeUiMode? targetMode}) =>
      _ref
          .read(uiPrefsProvider.notifier)
          .setAccentColor(color, targetMode: targetMode);

  @override
  Future<void> setAccentFromCover(
    bool enabled, {
    WindChimeUiMode? targetMode,
  }) => _ref
      .read(uiPrefsProvider.notifier)
      .setAccentFromCover(enabled, targetMode: targetMode);

  @override
  Future<void> setBlurIntensity(double sigma, {WindChimeUiMode? targetMode}) =>
      _ref
          .read(uiPrefsProvider.notifier)
          .commitBlurIntensity(sigma, targetMode: targetMode);

  @override
  Future<void> setLyricsFontSize(double size, {WindChimeUiMode? targetMode}) =>
      _ref
          .read(uiPrefsProvider.notifier)
          .setLyricsFontSize(size, targetMode: targetMode);

  @override
  WindChimeHapticTuningSnapshot readHapticTuning() {
    final prefs = _ref.read(uiPrefsProvider);
    return WindChimeHapticTuningSnapshot(
      enabled: prefs.hapticEnabled,
      strength: prefs.hapticStrength,
      hasAmplitudeControl: prefs.hasAmplitudeControl,
    );
  }

  @override
  Future<void> setHapticEnabled(bool enabled) =>
      _ref.read(uiPrefsProvider.notifier).setHapticEnabled(enabled);

  @override
  void previewHapticStrength(double strength) {
    final snapped =
        ((strength.clamp(
                  WindChimeHaptics.minStrength,
                  WindChimeHaptics.maxStrength,
                ) *
                100)
            .round()) /
        100.0;
    final bucket = (snapped * 100).round() ~/ 5;
    _ref.read(uiPrefsProvider.notifier).setHapticStrengthPreview(snapped);
    if (bucket != _lastHapticBucket) {
      _lastHapticBucket = bucket;
      WindChimeHaptics.previewTapThrottled();
    }
  }

  @override
  Future<void> commitHapticStrength(
    double strength, {
    bool playConfirmTap = false,
  }) async {
    final snapped =
        ((strength.clamp(
                  WindChimeHaptics.minStrength,
                  WindChimeHaptics.maxStrength,
                ) *
                100)
            .round()) /
        100.0;
    _lastHapticBucket = (snapped * 100).round() ~/ 5;
    await _ref.read(uiPrefsProvider.notifier).commitHapticStrength(snapped);
    if (playConfirmTap) {
      WindChimeHaptics.tap();
    }
  }

  @override
  void previewHapticPulse([
    WindChimeHapticPattern pattern = WindChimeHapticPattern.tap,
  ]) {
    WindChimeHaptics.trigger(pattern);
  }
}
