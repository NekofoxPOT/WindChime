import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:windchime/core/l10n/windchime_l10n.dart';
import 'package:windchime/core/platform/windchime_haptics.dart';
import 'package:windchime/core/state/windchime_state.dart';
import 'package:windchime/core/ui_host/windchime_ui_contract.dart';
import 'package:windchime/core/ui_host/windchime_ui_mode.dart';

export 'package:windchime/core/platform/windchime_haptics.dart'
    show WindChimeHapticPattern;
export 'package:windchime/core/ui_host/windchime_ui_contract.dart'
    show WindChimeHapticTuningInterface, WindChimeHapticTuningSnapshot;
export 'package:windchime/core/ui_host/windchime_ui_mode.dart'
    show WindChimeUiMode;

/// Builder signature for custom-skinned themes (e.g. Liquid Glass in `fluid_ui`
/// or future pluggable themes) consuming the per-theme haptic switch interface.
typedef WindChimeHapticTunerBuilder =
    Widget Function(
      BuildContext context,
      WindChimeHapticTuningSnapshot snapshot,
      WindChimeHapticTuningInterface controller,
    );

/// Unified reusable per-theme haptic ON/OFF switch component & interface (D20 / D21).
///
/// Haptic feedback always operates at maximum tactile intensity; each theme owns
/// an isolated ON/OFF switch (`ui.theme.<theme_id>.haptic_enabled`) exposed through
/// one consistent contract:
///
/// - Use [WindChimeHapticTuner.builder] when a theme renders its own custom switch
///   chrome (e.g. Liquid Glass toggle in `fluid_ui`).
/// - Use [WindChimeHapticTuner] directly for a drop-in themed switch card.
class WindChimeHapticTuner extends ConsumerStatefulWidget {
  const WindChimeHapticTuner({
    super.key,
    required this.accentColor,
    required this.textPrimary,
    required this.textSecondary,
    this.targetMode,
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
    this.targetMode,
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

  final WindChimeUiMode? targetMode;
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
  @override
  Future<void> setHapticEnabled(bool enabled, {WindChimeUiMode? targetMode}) {
    return ref
        .read(uiPrefsProvider.notifier)
        .setHapticEnabled(enabled, targetMode: targetMode ?? widget.targetMode);
  }

  @override
  void previewHapticPulse([
    WindChimeHapticPattern pattern = WindChimeHapticPattern.tap,
  ]) {
    WindChimeHaptics.trigger(pattern);
  }

  @override
  Widget build(BuildContext context) {
    final enabled = ref.watch(
      uiPrefsProvider.select(
        (s) => widget.targetMode == null
            ? s.hapticEnabled
            : s.prefsFor(widget.targetMode!).hapticEnabled,
      ),
    );
    final snapshot = WindChimeHapticTuningSnapshot(enabled: enabled);

    if (widget.builder != null) {
      return widget.builder!(context, snapshot, this);
    }

    final l10n = ref.watch(windChimeL10nProvider);
    final subtitle = l10n.hapticFeedbackSubtitle(enabled: snapshot.enabled);

    if (widget.useSwitchListTile) {
      return SwitchListTile(
        key: const ValueKey<String>('windchime_haptic_tuner_switch'),
        title: Text(l10n.hapticFeedbackTitle),
        subtitle: Text(
          subtitle,
          style: TextStyle(fontSize: 12, color: widget.textSecondary),
        ),
        value: snapshot.enabled,
        onChanged: (v) => unawaited(setHapticEnabled(v)),
      );
    }

    final content = Row(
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
