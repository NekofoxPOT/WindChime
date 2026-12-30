import 'dart:async';

import 'package:flutter/services.dart';
import 'package:windchime/core/platform/platform_bridge.dart';

/// Standardized tactile haptic pulse patterns exposed to every WindChime theme
/// through [WindChimeHaptics] and the reusable [WindChimeHapticTuner] interface.
enum WindChimeHapticPattern {
  tick,
  tap,
  impact,
  heavy,
}

/// Unified tactile haptic feedback engine for WindChime (铃音).
///
/// Replaces Flutter's faint fixed-constant `HapticFeedback.selectionClick` (`CLOCK_TICK`)
/// with crisp, tunable Android `Vibrator` / `VibrationEffect.createOneShot(durationMs, amplitude)`
/// pulses (`amplitude` in `1..255` on API 26+ hardware supporting amplitude control, or
/// duration-tuned `DEFAULT_AMPLITUDE` / legacy `vibrate(durationMs)` on API 24–25 & non-amplitude
/// motors), while degrading cleanly to Flutter's `HapticFeedback` in widget tests / desktop.
abstract final class WindChimeHaptics {
  static const double defaultStrength = 0.75;
  static const double minStrength = 0.10;
  static const double maxStrength = 1.00;

  /// Baseline pulse values at `defaultStrength = 0.75`.
  /// Subtle rapid-tick pulse for scrolling index / 100-step volume sweeps / FLIP swaps.
  static const int tickDurationMs = 12;
  static const int tickAmplitude = 140;

  /// Crisp button/tab click for Taskbar taps, category tabs, toggles, and menu triggers.
  static const int tapDurationMs = 16;
  static const int tapAmplitude = 175;

  /// Satisfying primary transport / confirmation click for Play/Pause, Prev/Next, Mini-Bar swipe.
  static const int impactDurationMs = 22;
  static const int impactAmplitude = 215;

  /// Decisive pulse for 500ms long-press scrub, queue swipe-delete, drag-handle grab, Reset App.
  static const int heavyDurationMs = 30;
  static const int heavyAmplitude = 245;

  static bool _enabled = true;
  static double _strength = defaultStrength;
  static int _lastThrottledTickUs = 0;

  static bool get enabled => _enabled;
  static double get strength => _strength;

  /// Applies user preferences from Settings (`触感震动` toggle + `震动强度` slider).
  static void configure({bool? enabled, double? strength}) {
    if (enabled != null) {
      _enabled = enabled;
    }
    if (strength != null) {
      _strength = strength.clamp(minStrength, maxStrength);
    }
  }

  /// Scales pulse duration monotonically across `[minStrength..maxStrength]` so BOTH
  /// amplitude-capable motors (e.g. K20 Pro) and duration-only motors (e.g. MIAD01, P50 Pro)
  /// deliver clearly distinct light-to-strong tactile steps, matching exact baselines at `0.75`.
  static int resolveDurationMs(int baseMs, double strength) {
    final s = strength.clamp(minStrength, maxStrength);
    // At s = 0.75 -> 0.35 + 0.8667 * 0.75 = 1.000 (exact baseline)
    // At s = 0.10 -> 0.437× (crisp feather-light); at s = 1.00 -> 1.217× (solid punch)
    return (baseMs * (0.35 + 0.8667 * s)).round().clamp(5, 60);
  }

  /// Scales `VibrationEffect` amplitude (`1..255`) monotonically across `[minStrength..maxStrength]`,
  /// hitting exact baseline amplitudes at `defaultStrength = 0.75`.
  static int resolveAmplitude(int baseAmplitude, double strength) {
    final s = strength.clamp(minStrength, maxStrength);
    // At s = 0.75 -> 0.20 + 1.0667 * 0.75 = 1.000 (exact baseline)
    return (baseAmplitude * (0.20 + 1.0667 * s)).round().clamp(1, 255);
  }

  static void tick() => _fire(
    durationMs: tickDurationMs,
    amplitude: tickAmplitude,
    fallback: HapticFeedback.selectionClick,
  );

  /// Throttled tick for high-granularity drags (e.g. 100-step Hi-Fi volume sweeps on MIAD01)
  /// so rapid sweeps stay velvety without saturating the vibration motor.
  static void tickThrottled({int minIntervalMs = 40}) {
    final nowUs = DateTime.now().microsecondsSinceEpoch;
    if (nowUs - _lastThrottledTickUs < minIntervalMs * 1000) return;
    _lastThrottledTickUs = nowUs;
    tick();
  }

  /// Throttled live preview click used while dragging the Settings haptic strength slider.
  static void previewTapThrottled({int minIntervalMs = 60}) {
    final nowUs = DateTime.now().microsecondsSinceEpoch;
    if (nowUs - _lastThrottledTickUs < minIntervalMs * 1000) return;
    _lastThrottledTickUs = nowUs;
    tap();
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

  /// Fires a standardized [WindChimeHapticPattern] pulse.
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
          durationMs: resolveDurationMs(durationMs, _strength),
          amplitude: resolveAmplitude(amplitude, _strength),
        ),
      );
    } else {
      unawaited(fallback());
    }
  }
}
