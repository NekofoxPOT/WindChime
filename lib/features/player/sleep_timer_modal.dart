import 'dart:async';
import 'dart:ui';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:windchime/app/shell/navigation_state.dart';
import 'package:windchime/app/state/windchime_state.dart';
import 'package:windchime/app/theme/windchime_glass_theme.dart';
import 'package:windchime/app/theme/windchime_motion.dart';
import 'package:windchime/app/widgets/feather_mask.dart';
import 'package:windchime/app/widgets/glass_container.dart';
import 'package:windchime/app/widgets/glass_toggle.dart';
import 'package:windchime/app/widgets/tactile_glass_button.dart';
import 'package:windchime/src/rust/api/commands/playback.dart' as rust_pb;

/// 3D Cylindrical Infinite-Loop Sleep Timer Overlay (`blur(20px)`, doc/03 §2.4).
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

  Future<void> _confirmTimer() async {
    final totalSec = _selectedHour * 3600 + _selectedMinute * 60;
    if (totalSec <= 0) {
      ref.read(toastProvider.notifier).show('请先选择一个大于 0 分钟的定时哦');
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
    final timerState = ref.watch(sleepTimerProvider);

    return Positioned.fill(
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => ref.read(shellNavigationProvider.notifier).closeModal(),
        child: BackdropFilter(
          filter: ImageFilter.blur(sigmaX: 20, sigmaY: 20),
          child: Container(
            color: Colors.black.withValues(alpha: 0.28),
            alignment: Alignment.center,
            padding: const EdgeInsets.symmetric(horizontal: 24),
            child: GestureDetector(
              onTap: () {}, // Prevent backdrop dismiss when tapping inside modal
              child: TweenAnimationBuilder<double>(
                tween: Tween<double>(begin: 0.85, end: 1.0),
                duration: WindChimeMotion.standard,
                curve: WindChimeMotion.jelly,
                builder: (context, scale, child) =>
                    Transform.scale(scale: scale, child: child),
                child: WindChimeGlassContainer(
                  width: 300,
                  borderRadius: BorderRadius.circular(25),
                  padding: const EdgeInsets.all(20),
                  surfaceTint: glass.isLightCover
                      ? Colors.white.withValues(alpha: 0.30)
                      : Colors.black.withValues(alpha: 0.26),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        '睡眠定时',
                        style: TextStyle(
                          fontSize: 17,
                          fontWeight: FontWeight.w700,
                          color: glass.foregroundStrongColor,
                        ),
                      ),
                      if (timerState.active) ...[
                        const SizedBox(height: 6),
                        Text(
                          '剩余 ${formatDurationMs(timerState.remainingSec * 1000)}',
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                            color: glass.accentColor,
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                        ),
                      ],
                      const SizedBox(height: 14),
                      // Dual infinite-loop cylindrical perspective wheels (doc/03 §2.4)
                      SizedBox(
                        height: 190,
                        child: WindChimeFeatherMask(
                          preset: WindChimeFeatherPreset.wheelCylinder20,
                          child: Row(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              _buildLoopWheel(
                                controller: _hourController,
                                itemCount: 24,
                                selectedValue: _selectedHour,
                                glass: glass,
                                onChanged: (v) {
                                  HapticFeedback.selectionClick();
                                  setState(() => _selectedHour = v);
                                },
                              ),
                              Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 6,
                                ),
                                child: Text(
                                  '时',
                                  style: TextStyle(
                                    fontSize: 14,
                                    fontWeight: FontWeight.w600,
                                    color: glass.foregroundMutedColor,
                                  ),
                                ),
                              ),
                              _buildLoopWheel(
                                controller: _minuteController,
                                itemCount: 60,
                                selectedValue: _selectedMinute,
                                glass: glass,
                                onChanged: (v) {
                                  HapticFeedback.selectionClick();
                                  setState(() => _selectedMinute = v);
                                },
                              ),
                              Padding(
                                padding: const EdgeInsets.only(left: 6),
                                child: Text(
                                  '分',
                                  style: TextStyle(
                                    fontSize: 14,
                                    fontWeight: FontWeight.w600,
                                    color: glass.foregroundMutedColor,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                      const SizedBox(height: 12),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Text(
                            '播完当前歌曲再停止',
                            style: TextStyle(
                              fontSize: 13.5,
                              fontWeight: FontWeight.w600,
                              color: glass.foregroundStrongColor,
                            ),
                          ),
                          WindChimeGlassToggle(
                            value: _stopAfterCurrent,
                            onChanged: (v) =>
                                setState(() => _stopAfterCurrent = v),
                          ),
                        ],
                      ),
                      const SizedBox(height: 16),
                      Row(
                        children: [
                          Expanded(
                            child: WindChimeTactileButton(
                              useGlassContainer: true,
                              height: 44,
                              borderRadius: BorderRadius.circular(22),
                              onTap: timerState.active
                                  ? () => unawaited(_cancelTimer())
                                  : () => ref
                                        .read(shellNavigationProvider.notifier)
                                        .closeModal(),
                              builder: (_, fg, _) => Text(
                                timerState.active ? '取消定时' : '关闭',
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
                          const SizedBox(width: 12),
                          Expanded(
                            child: WindChimeTactileButton(
                              useGlassContainer: true,
                              height: 44,
                              borderRadius: BorderRadius.circular(22),
                              isActive: true,
                              onTap: () => unawaited(_confirmTimer()),
                              builder: (_, fg, _) => Text(
                                '启动定时',
                                style: TextStyle(
                                  fontSize: 14,
                                  fontWeight: FontWeight.w700,
                                  color: fg,
                                ),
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
    return SizedBox(
      width: 82,
      child: ListWheelScrollView.useDelegate(
        controller: controller,
        itemExtent: 46,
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
                  fontSize: isCenter ? 36 : 24,
                  fontWeight: FontWeight.w700,
                  color: isCenter
                      ? glass.accentColor
                      : glass.foregroundMutedColor,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            );
          }),
        ),
      ),
    );
  }
}
