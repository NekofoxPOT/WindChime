import 'dart:async';

import 'package:flutter/services.dart';
import 'package:windchime/app/platform/platform_bridge.dart';

/// Central haptic feedback entrypoint.
///
/// Flutter's `HapticFeedback` is a no-op on the HarmonyOS shell, so on ohos we
/// route taps through the native `vibrator` preset effect instead.
class WindChimeHaptics {
  const WindChimeHaptics._();

  static void selectionClick() => _fire(HapticFeedback.selectionClick);

  static void lightImpact() => _fire(HapticFeedback.lightImpact);

  static void mediumImpact() => _fire(HapticFeedback.mediumImpact);

  static void heavyImpact() => _fire(HapticFeedback.heavyImpact);

  static void vibrate() => _fire(HapticFeedback.vibrate);

  static void _fire(Future<void> Function() fallback) {
    if (WindChimePlatformBridge.instance.isOhosHost) {
      unawaited(WindChimePlatformBridge.instance.vibrate());
      return;
    }
    unawaited(fallback());
  }
}
