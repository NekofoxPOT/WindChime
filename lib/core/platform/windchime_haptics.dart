import 'dart:async';

import 'package:flutter/services.dart';
import 'package:windchime/core/platform/platform_bridge.dart';

/// Standardized tactile haptic pulse patterns exposed to every WindChime theme
/// through [WindChimeHaptics] and the reusable [WindChimeHapticTuner] switch interface.
enum WindChimeHapticPattern {
  tick,
  tap,
  impact,
  heavy,
}

/// Unified tactile haptic feedback engine for WindChime (铃音).
///
/// Delivers crisp maximum-intensity Android `Vibrator` / `VibrationEffect.createOneShot`
/// pulses with a clean per-theme ON/OFF switch interface (`enabled` / `setEnabled`),
/// degrading gracefully to Flutter's `HapticFeedback` in widget tests / desktop.
abstract final class WindChimeHaptics {
  /// Maximum-intensity pulse definitions (no strength slider needed).
  /// Subtle rapid-tick pulse for scrolling index / 100-step volume sweeps / FLIP swaps.
  static const int tickDurationMs = 15;
  static const int tickAmplitude = 177;

  /// Crisp button/tab click for Taskbar taps, category tabs, toggles, and menu triggers.
  static const int tapDurationMs = 19;
  static const int tapAmplitude = 222;

  /// Satisfying primary transport / confirmation click for Play/Pause, Prev/Next, Mini-Bar swipe.
  static const int impactDurationMs = 27;
  static const int impactAmplitude = 255;

  /// Decisive pulse for long-press scrub, queue swipe-delete, drag-handle grab, Reset App.
  static const int heavyDurationMs = 37;
  static const int heavyAmplitude = 255;

  static bool _enabled = true;
  static int _lastThrottledTickUs = 0;

  static bool get enabled => _enabled;

  /// Enables or disables haptic pulses for the active theme.
  static void setEnabled(bool enabled) {
    _enabled = enabled;
  }

  /// Convenience configuration entry point.
  static void configure({bool? enabled}) {
    if (enabled != null) {
      _enabled = enabled;
    }
  }

  static void tick() => _fire(
    durationMs: tickDurationMs,
    amplitude: tickAmplitude,
    fallback: HapticFeedback.selectionClick,
  );

  /// Throttled tick for high-granularity drags (e.g. 100-step Hi-Fi volume sweeps)
  /// so rapid sweeps stay velvety without saturating the vibration motor.
  static void tickThrottled({int minIntervalMs = 40}) {
    final nowUs = DateTime.now().microsecondsSinceEpoch;
    if (nowUs - _lastThrottledTickUs < minIntervalMs * 1000) return;
    _lastThrottledTickUs = nowUs;
    tick();
  }

  static void tap() => _fire(
    durationMs: tapDurationMs,
    amplitude: tapAmplitude,
    fallback: HapticFeedback.lightImpact,
  );

  static void impact() => _fire(
    durationMs: impactDurationMs,
    amplitude: impactAmplitude,
    fallback: HapticFeedback.mediumImpact,
  );

  static void heavy() => _fire(
    durationMs: heavyDurationMs,
    amplitude: heavyAmplitude,
    fallback: HapticFeedback.heavyImpact,
  );

  /// Fires a standardized [WindChimeHapticPattern] pulse when enabled.
  static void trigger(WindChimeHapticPattern pattern) {
    switch (pattern) {
      case WindChimeHapticPattern.tick:
        tick();
      case WindChimeHapticPattern.tap:
        tap();
      case WindChimeHapticPattern.impact:
        impact();
      case WindChimeHapticPattern.heavy:
        heavy();
    }
  }

  static void _fire({
    required int durationMs,
    required int amplitude,
    required Future<void> Function() fallback,
  }) {
    if (!_enabled) return;
    final bridge = WindChimePlatformBridge.instance;
    if (bridge.isAndroidHost) {
      unawaited(
        bridge.triggerHaptic(
          durationMs: durationMs,
          amplitude: amplitude,
        ),
      );
    } else {
      unawaited(fallback());
    }
  }
}
