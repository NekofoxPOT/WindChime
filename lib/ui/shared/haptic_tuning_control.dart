import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:windchime/core/l10n/windchime_l10n.dart';
import 'package:windchime/core/platform/windchime_haptics.dart';
import 'package:windchime/core/state/windchime_state.dart';
import 'package:windchime/core/ui_host/windchime_ui_contract.dart';

export 'package:windchime/core/platform/windchime_haptics.dart'
    show WindChimeHapticPattern;
export 'package:windchime/core/ui_host/windchime_ui_contract.dart'
    show WindChimeHapticTuningInterface, WindChimeHapticTuningSnapshot;

/// Builder signature for custom-skinned themes (e.g. Liquid Glass in `fluid_ui`
/// or future pluggable themes) consuming the unified haptic tuning engine.
typedef WindChimeHapticTunerBuilder =
    Widget Function(
      BuildContext context,
      WindChimeHapticTuningSnapshot snapshot,
      WindChimeHapticTuningInterface controller,
    );

/// Unified reusable haptic parameter tuning component & interface (D20 / D21).
///
/// Centralizes haptic enable/disable persistence, 1%-snapped strength updates,
/// 5%-bucket live tactile preview throttling, and standardized test pulses so
/// every theme (`fluid_ui`, `agile_ui`, `native_ui`, or future third-party themes)
/// tunes WindChime's global vibration motor through one consistent contract:
///
/// - Use [WindChimeHapticTuner.builder] when a theme renders its own custom
///   toggle/slider chrome (e.g. Liquid Glass capsule slider in `fluid_ui`).
/// - Use [WindChimeHapticTuner] directly for a drop-in themed tuning card.
class WindChimeHapticTuner extends ConsumerStatefulWidget {
  const WindChimeHapticTuner({
    super.key,
    required this.accentColor,
    required this.textPrimary,
    required this.textSecondary,
    this.surfaceColor,
    this.borderColor,
    this.borderRadius = 20.0,
    this.padding = const EdgeInsets.all(16),
    this.switchBuilder,
    this.useSwitchListTile = false,
  }) : builder = null;

  /// Headless builder constructor exposing live [WindChimeHapticTuningSnapshot]
  /// and [WindChimeHapticTuningInterface] to any custom theme UI.
  const WindChimeHapticTuner.builder({
    super.key,
    required WindChimeHapticTunerBuilder this.builder,
  }) : accentColor = Colors.white,
       textPrimary = Colors.white,
       textSecondary = Colors.white70,
       surfaceColor = null,
       borderColor = null,
       borderRadius = 0.0,
       padding = EdgeInsets.zero,
       switchBuilder = null,
       useSwitchListTile = false;

  final WindChimeHapticTunerBuilder? builder;
  final Color accentColor;
  final Color textPrimary;
  final Color textSecondary;
  final Color? surfaceColor;
  final Color? borderColor;
  final double borderRadius;
  final EdgeInsetsGeometry padding;
  final Widget Function(bool value, ValueChanged<bool> onChanged)?
  switchBuilder;
  final bool useSwitchListTile;

  @override
  ConsumerState<WindChimeHapticTuner> createState() =>
      _WindChimeHapticTunerState();
}

class _WindChimeHapticTunerState extends ConsumerState<WindChimeHapticTuner>
    implements WindChimeHapticTuningInterface {
  int _lastHapticBucket = -1;

  double _snapStrength(double raw) {
    final clamped = raw.clamp(
      WindChimeHaptics.minStrength,
      WindChimeHaptics.maxStrength,
    );
    return (clamped * 100).round() / 100.0;
  }

  @override
  Future<void> setHapticEnabled(bool enabled) {
    return ref.read(uiPrefsProvider.notifier).setHapticEnabled(enabled);
  }

  @override
  void previewHapticStrength(double strength) {
    final snapped = _snapStrength(strength);
    final bucket = (snapped * 100).round() ~/ 5;
    ref.read(uiPrefsProvider.notifier).setHapticStrengthPreview(snapped);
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
    final snapped = _snapStrength(strength);
    _lastHapticBucket = (snapped * 100).round() ~/ 5;
    await ref.read(uiPrefsProvider.notifier).commitHapticStrength(snapped);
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

  @override
  Widget build(BuildContext context) {
    final tuple = ref.watch(
      uiPrefsProvider.select(
        (s) => (
          enabled: s.hapticEnabled,
          strength: s.hapticStrength,
          hasAmplitudeControl: s.hasAmplitudeControl,
        ),
      ),
    );
    final snapshot = WindChimeHapticTuningSnapshot(
      enabled: tuple.enabled,
      strength: tuple.strength,
      hasAmplitudeControl: tuple.hasAmplitudeControl,
    );

    if (widget.builder != null) {
      return widget.builder!(context, snapshot, this);
    }

    final l10n = ref.watch(windChimeL10nProvider);
    final subtitle = l10n.hapticFeedbackSubtitle(
      enabled: snapshot.enabled,
      percent: snapshot.strengthPercent,
    );

    if (widget.useSwitchListTile) {
      return Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          SwitchListTile(
            title: Text(l10n.hapticFeedbackTitle),
            subtitle: Text(
              subtitle,
              style: TextStyle(fontSize: 12, color: widget.textSecondary),
            ),
            value: snapshot.enabled,
            onChanged: (v) => unawaited(setHapticEnabled(v)),
          ),
          if (snapshot.enabled)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
              child: Slider(
                value: snapshot.strength.clamp(
                  snapshot.minStrength,
                  snapshot.maxStrength,
                ),
                min: snapshot.minStrength,
                max: snapshot.maxStrength,
                onChanged: previewHapticStrength,
                onChangeEnd: (v) => unawaited(commitHapticStrength(v)),
              ),
            ),
        ],
      );
    }

    final content = Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    l10n.hapticFeedbackTitle,
                    style: TextStyle(
                      fontSize: 14.5,
                      fontWeight: FontWeight.w600,
                      color: widget.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    subtitle,
                    style: TextStyle(fontSize: 11.5, color: widget.textSecondary),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 10),
            if (widget.switchBuilder != null)
              KeyedSubtree(
                key: const ValueKey<String>('windchime_haptic_tuner_switch'),
                child: widget.switchBuilder!(
                  snapshot.enabled,
                  (v) => unawaited(setHapticEnabled(v)),
                ),
              )
            else
              Switch(
                key: const ValueKey<String>('windchime_haptic_tuner_switch'),
                value: snapshot.enabled,
                activeThumbColor: widget.accentColor,
                onChanged: (v) => unawaited(setHapticEnabled(v)),
              ),
          ],
        ),
        if (snapshot.enabled) ...[
          const SizedBox(height: 6),
          Slider(
            value: snapshot.strength.clamp(
              snapshot.minStrength,
              snapshot.maxStrength,
            ),
            min: snapshot.minStrength,
            max: snapshot.maxStrength,
            onChanged: previewHapticStrength,
            onChangeEnd: (v) => unawaited(commitHapticStrength(v)),
          ),
        ],
      ],
    );

    if (widget.surfaceColor == null && widget.borderColor == null) {
      return Padding(padding: widget.padding, child: content);
    }

    return Container(
      padding: widget.padding,
      decoration: BoxDecoration(
        color: widget.surfaceColor,
        borderRadius: BorderRadius.circular(widget.borderRadius),
        border: widget.borderColor != null
            ? Border.all(color: widget.borderColor!, width: 1.0)
            : null,
      ),
      child: content,
    );
  }
}
