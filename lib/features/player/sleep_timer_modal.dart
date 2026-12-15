import 'dart:async';
import 'dart:ui';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:windchime/app/shell/navigation_state.dart';
import 'package:windchime/app/state/windchime_state.dart';
import 'package:windchime/app/theme/windchime_glass_theme.dart';
import 'package:windchime/app/theme/windchime_l10n.dart';
import 'package:windchime/app/theme/windchime_motion.dart';
import 'package:windchime/app/widgets/feather_mask.dart';
import 'package:windchime/app/widgets/glass_container.dart';
import 'package:windchime/app/widgets/glass_toggle.dart';
import 'package:windchime/app/widgets/tactile_glass_button.dart';
import 'package:windchime/src/rust/api/commands/playback.dart' as rust_pb;

/// 3D Cylindrical Infinite-Loop Sleep Timer Overlay reproducing `sleep_timer.css` (`ref_sleep.png`):
/// Fullscreen `blur(20px)` glass veil + crystal `.box_color` panel scaling `0.85 -> 1.0`
/// with `300ms` jelly elastic overshoot.
class WindChimeSleepTimerModal extends ConsumerStatefulWidget {
  const WindChimeSleepTimerModal({super.key});

  @override
  ConsumerState<WindChimeSleepTimerModal> createState() =>
      _WindChimeSleepTimerModalState();
}

class _WindChimeSleepTimerModalState
    extends ConsumerState<WindChimeSleepTimerModal> {
  late FixedExtentScrollController _hourController;
  late FixedExtentScrollController _minuteController;

  int _selectedHour = 0;
  int _selectedMinute = 30;
  bool _stopAfterCurrent = false;

  @override
  void initState() {
    super.initState();
    final timer = ref.read(sleepTimerProvider);
    if (timer.active && timer.remainingSec > 0) {
      _selectedHour = (timer.remainingSec ~/ 3600).clamp(0, 23);
      _selectedMinute = ((timer.remainingSec % 3600) ~/ 60).clamp(0, 59);
      _stopAfterCurrent = timer.stopAfterCurrent;
    }
    _hourController = FixedExtentScrollController(initialItem: _selectedHour);
    _minuteController = FixedExtentScrollController(
      initialItem: _selectedMinute,
    );
  }

  @override
  void dispose() {
    _hourController.dispose();
    _minuteController.dispose();
    super.dispose();
  }

  Future<void> _confirmTimer(WindChimeL10n l10n) async {
    final totalSec = _selectedHour * 3600 + _selectedMinute * 60;
    if (totalSec <= 0) {
      ref.read(toastProvider.notifier).show(l10n.selectPositiveDuration);
      return;
    }
    HapticFeedback.lightImpact();
    await rust_pb.setSleepTimer(
      durationSec: totalSec,
      stopAfterCurrent: _stopAfterCurrent,
    );
    if (!mounted) return;
    ref.read(shellNavigationProvider.notifier).closeModal();
  }

  Future<void> _cancelTimer() async {
    HapticFeedback.selectionClick();
    await rust_pb.cancelSleepTimer();
    if (!mounted) return;
    ref.read(shellNavigationProvider.notifier).closeModal();
  }

  @override
  Widget build(BuildContext context) {
    final glass = WindChimeGlassTheme.of(context);
    final l10n = ref.watch(windChimeL10nProvider);
    final timerState = ref.watch(sleepTimerProvider);

    return Positioned.fill(
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => ref.read(shellNavigationProvider.notifier).closeModal(),
        child: TweenAnimationBuilder<double>(
          tween: Tween<double>(begin: 0.0, end: 20.0),
          duration: WindChimeMotion.standard,
          curve: Curves.ease,
          builder: (_, sigma, child) {
            if (sigma <= 0.05) return child!;
            return BackdropFilter(
              filter: ImageFilter.blur(sigmaX: sigma, sigmaY: sigma),
              child: child,
            );
          },
          child: Container(
            color: Colors.transparent,
            alignment: Alignment.center,
            padding: const EdgeInsets.symmetric(horizontal: 24),
            child: GestureDetector(
              onTap: () {},
              child: TweenAnimationBuilder<double>(
                tween: Tween<double>(begin: 0.85, end: 1.0),
                duration: WindChimeMotion.standard,
                curve: WindChimeMotion.jelly,
                builder: (context, scale, child) =>
                    Transform.scale(scale: scale, child: child),
                child: WindChimeGlassContainer(
                  width: 312,
                  borderRadius: BorderRadius.circular(25),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 24,
                    vertical: 28,
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (timerState.active) ...[
                        Text(
                          l10n.remainingTime(
                            formatDurationMs(timerState.remainingSec * 1000),
                          ),
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w700,
                            color: glass.accentColor,
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                        ),
                        const SizedBox(height: 8),
                      ],
                      // Dual infinite-loop cylindrical perspective wheels (`00 : 30`)
                      Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        crossAxisAlignment: CrossAxisAlignment.center,
                        children: [
                          Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              SizedBox(
                                width: 84,
                                height: 184,
                                child: WindChimeFeatherMask(
                                  preset: WindChimeFeatherPreset.wheelCylinder20,
                                  child: _buildLoopWheel(
                                    controller: _hourController,
                                    itemCount: 24,
                                    selectedValue: _selectedHour,
                                    glass: glass,
                                    onChanged: (v) {
                                      HapticFeedback.selectionClick();
                                      setState(() => _selectedHour = v);
                                    },
                                  ),
                                ),
                              ),
                              const SizedBox(height: 6),
                              Text(
                                l10n.hours,
                                style: TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w600,
                                  color: glass.foregroundMutedColor,
                                ),
                              ),
                            ],
                          ),
                          Padding(
                            padding: const EdgeInsets.only(
                              left: 8,
                              right: 8,
                              bottom: 22,
                            ),
                            child: Text(
                              ':',
                              style: TextStyle(
                                fontSize: 34,
                                fontWeight: FontWeight.w700,
                                color: glass.foregroundColor,
                              ),
                            ),
                          ),
                          Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              SizedBox(
                                width: 84,
                                height: 184,
                                child: WindChimeFeatherMask(
                                  preset: WindChimeFeatherPreset.wheelCylinder20,
                                  child: _buildLoopWheel(
                                    controller: _minuteController,
                                    itemCount: 60,
                                    selectedValue: _selectedMinute,
                                    glass: glass,
                                    onChanged: (v) {
                                      HapticFeedback.selectionClick();
                                      setState(() => _selectedMinute = v);
                                    },
                                  ),
                                ),
                              ),
                              const SizedBox(height: 6),
                              Text(
                                l10n.minutes,
                                style: TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w600,
                                  color: glass.foregroundMutedColor,
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
                      const SizedBox(height: 18),
                      // Full-width balanced glass buttons (`开始计时` | `取消`)
                      Row(
                        children: [
                          Expanded(
                            child: WindChimeTactileButton(
                              useGlassContainer: true,
                              width: double.infinity,
                              height: 44,
                              padding: const EdgeInsets.symmetric(
                                horizontal: 14,
                              ),
                              borderRadius: BorderRadius.circular(22),
                              onTap: () => unawaited(_confirmTimer(l10n)),
                              builder: (_, fg, _) => Text(
                                l10n.startTimer,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 14,
                                  fontWeight: FontWeight.w600,
                                  color: fg,
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: WindChimeTactileButton(
                              useGlassContainer: true,
                              width: double.infinity,
                              height: 44,
                              padding: const EdgeInsets.symmetric(
                                horizontal: 14,
                              ),
                              borderRadius: BorderRadius.circular(22),
                              onTap: timerState.active
                                  ? () => unawaited(_cancelTimer())
                                  : () => ref
                                        .read(shellNavigationProvider.notifier)
                                        .closeModal(),
                              builder: (_, fg, _) => Text(
                                timerState.active
                                    ? l10n.cancelTimer
                                    : l10n.cancel,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 14,
                                  fontWeight: FontWeight.w600,
                                  color: timerState.active
                                      ? glass.warningColor
                                      : fg,
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 18),
                      // Recessed toggle + label (`sleep_timer_checkbox`)
                      Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          WindChimeGlassToggle(
                            value: _stopAfterCurrent,
                            onChanged: (v) =>
                                setState(() => _stopAfterCurrent = v),
                          ),
                          const SizedBox(width: 10),
                          Flexible(
                            child: Text(
                              l10n.stopAfterCurrentTrack,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w500,
                                color: glass.foregroundColor,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildLoopWheel({
    required FixedExtentScrollController controller,
    required int itemCount,
    required int selectedValue,
    required WindChimeGlassTheme glass,
    required ValueChanged<int> onChanged,
  }) {
    return ListWheelScrollView.useDelegate(
      controller: controller,
      itemExtent: 56,
      perspective: 0.004,
      diameterRatio: 1.5,
      physics: const FixedExtentScrollPhysics(),
      onSelectedItemChanged: (idx) {
        final normalized = ((idx % itemCount) + itemCount) % itemCount;
        onChanged(normalized);
      },
      childDelegate: ListWheelChildLoopingListDelegate(
        children: List.generate(itemCount, (i) {
          final isCenter = i == selectedValue;
          return Center(
            child: Text(
              i.toString().padLeft(2, '0'),
              style: TextStyle(
                fontSize: isCenter ? 42 : 24,
                fontWeight: FontWeight.w700,
                color: isCenter
                    ? glass.foregroundStrongColor
                    : glass.foregroundMutedColor,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          );
        }),
      ),
    );
  }
}
