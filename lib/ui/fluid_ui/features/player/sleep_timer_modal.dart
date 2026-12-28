import 'dart:async';
import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:windchime/core/platform/windchime_haptics.dart';
import 'package:windchime/core/state/navigation_state.dart';
import 'package:windchime/core/state/windchime_state.dart';
import 'package:windchime/ui/fluid_ui/theme/windchime_glass_theme.dart';
import 'package:windchime/core/l10n/windchime_l10n.dart';
import 'package:windchime/ui/fluid_ui/theme/windchime_motion.dart';
import 'package:windchime/ui/fluid_ui/widgets/feather_mask.dart';
import 'package:windchime/ui/fluid_ui/widgets/glass_container.dart';
import 'package:windchime/ui/fluid_ui/widgets/glass_toggle.dart';
import 'package:windchime/ui/fluid_ui/widgets/tactile_glass_button.dart';
import 'package:windchime/ui/fluid_ui/widgets/windchime_icons.dart';
import 'package:windchime/src/rust/api/commands/playback.dart' as rust_pb;

/// 3D Cylindrical Infinite-Loop Sleep Timer Overlay reproducing `sleep_timer.css` (`ref_sleep.png`)
/// with continuous one-shot morph ("一镜到底", W40 #7) expanding seamlessly from the exact
/// circular Sleep Timer button (`originRect`) into the centered glass panel and back.
class WindChimeSleepTimerModal extends ConsumerStatefulWidget {
  const WindChimeSleepTimerModal({
    super.key,
    this.animation,
    this.originRect,
  });

  final Animation<double>? animation;
  final Rect? originRect;

  @override
  ConsumerState<WindChimeSleepTimerModal> createState() =>
      _WindChimeSleepTimerModalState();
}

class _WindChimeSleepTimerModalState
    extends ConsumerState<WindChimeSleepTimerModal>
    with SingleTickerProviderStateMixin {
  static const List<int> _quickPresetMinutes = [10, 30, 60, 120, 180, 360];

  late FixedExtentScrollController _hourController;
  late FixedExtentScrollController _minuteController;
  late final AnimationController _startGlowCtrl;

  int _selectedHour = 0;
  int _selectedMinute = 30;
  int _presetAnimEpoch = 0;
  bool _animatingPreset = false;

  @override
  void initState() {
    super.initState();
    final timer = ref.read(sleepTimerProvider);
    if (timer.active && timer.remainingSec > 0) {
      _selectedHour = (timer.remainingSec ~/ 3600).clamp(0, 23);
      _selectedMinute = ((timer.remainingSec % 3600) ~/ 60).clamp(0, 59);
    }
    _hourController = FixedExtentScrollController(initialItem: _selectedHour);
    _minuteController = FixedExtentScrollController(
      initialItem: _selectedMinute,
    );
    _startGlowCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 2600),
    )..repeat();
  }

  @override
  void dispose() {
    _startGlowCtrl.dispose();
    _hourController.dispose();
    _minuteController.dispose();
    super.dispose();
  }

  Future<void> _animateWheelToValue(
    FixedExtentScrollController controller,
    int itemCount,
    int targetValue,
  ) async {
    if (!controller.hasClients) return;
    final currentIdx = controller.selectedItem;
    final currentMod = ((currentIdx % itemCount) + itemCount) % itemCount;
    var delta = targetValue - currentMod;
    if (delta > itemCount ~/ 2) {
      delta -= itemCount;
    } else if (delta < -(itemCount ~/ 2)) {
      delta += itemCount;
    }
    if (delta == 0) return;
    await controller.animateToItem(
      currentIdx + delta,
      duration: const Duration(milliseconds: 280),
      curve: Curves.easeOutCubic,
    );
  }

  Future<void> _applyQuickPreset(int totalMinutes) async {
    final targetHour = (totalMinutes ~/ 60).clamp(0, 23);
    final targetMinute = (totalMinutes % 60).clamp(0, 59);
    WindChimeHaptics.tap();
    final epoch = ++_presetAnimEpoch;
    setState(() {
      _animatingPreset = true;
      _selectedHour = targetHour;
      _selectedMinute = targetMinute;
    });
    try {
      await Future.wait([
        _animateWheelToValue(_hourController, 24, targetHour),
        _animateWheelToValue(_minuteController, 60, targetMinute),
      ]);
    } finally {
      if (mounted && _presetAnimEpoch == epoch) {
        setState(() {
          _animatingPreset = false;
          _selectedHour = targetHour;
          _selectedMinute = targetMinute;
        });
      }
    }
  }

  Future<void> _confirmTimer(WindChimeL10n l10n) async {
    final totalSec = _selectedHour * 3600 + _selectedMinute * 60;
    if (totalSec <= 0) {
      ref.read(toastProvider.notifier).show(l10n.selectPositiveDuration);
      return;
    }
    final stopAfterCurrent = ref.read(uiPrefsProvider).sleepStopAfterCurrent;
    WindChimeHaptics.impact();
    await rust_pb.setSleepTimer(
      durationSec: totalSec,
      stopAfterCurrent: stopAfterCurrent,
    );
    if (!mounted) return;
    ref.read(shellNavigationProvider.notifier).closeModal();
  }

  Future<void> _cancelTimer() async {
    WindChimeHaptics.tap();
    await rust_pb.cancelSleepTimer();
    if (!mounted) return;
    ref.read(shellNavigationProvider.notifier).closeModal();
  }

  @override
  Widget build(BuildContext context) {
    final glass = WindChimeGlassTheme.of(context);
    final l10n = ref.watch(windChimeL10nProvider);
    final timerState = ref.watch(sleepTimerProvider);
    final stopAfterCurrent = ref.watch(
      uiPrefsProvider.select((s) => s.sleepStopAfterCurrent),
    );
    final selectedTotalMinutes = _selectedHour * 60 + _selectedMinute;
    final bool isWaitingTrackEnd =
        timerState.active &&
        timerState.remainingSec == 0 &&
        timerState.stopAfterCurrent;

    final cardContent = Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (timerState.active) ...[
          Text(
            isWaitingTrackEnd
                ? l10n.sleepWaitingTrackEnd
                : l10n.remainingTime(
                    formatDurationMs(timerState.remainingSec * 1000),
                  ),
            textAlign: TextAlign.center,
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
                  height: 168,
                  child: WindChimeFeatherMask(
                    preset: WindChimeFeatherPreset.wheelCylinder20,
                    child: _buildLoopWheel(
                      controller: _hourController,
                      itemCount: 24,
                      selectedValue: _selectedHour,
                      glass: glass,
                      onChanged: (v) {
                        if (_animatingPreset) return;
                        WindChimeHaptics.tick();
                        setState(() => _selectedHour = v);
                      },
                    ),
                  ),
                ),
                const SizedBox(height: 4),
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
              padding: const EdgeInsets.only(left: 8, right: 8, bottom: 20),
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
                  height: 168,
                  child: WindChimeFeatherMask(
                    preset: WindChimeFeatherPreset.wheelCylinder20,
                    child: _buildLoopWheel(
                      controller: _minuteController,
                      itemCount: 60,
                      selectedValue: _selectedMinute,
                      glass: glass,
                      onChanged: (v) {
                        if (_animatingPreset) return;
                        WindChimeHaptics.tick();
                        setState(() => _selectedMinute = v);
                      },
                    ),
                  ),
                ),
                const SizedBox(height: 4),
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
        const SizedBox(height: 14),
        // Quick duration presets (3×2 grid above the action buttons)
        Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            _buildPresetRow(
              presets: _quickPresetMinutes.sublist(0, 3),
              selectedTotalMinutes: selectedTotalMinutes,
            ),
            const SizedBox(height: 8),
            _buildPresetRow(
              presets: _quickPresetMinutes.sublist(3, 6),
              selectedTotalMinutes: selectedTotalMinutes,
            ),
          ],
        ),
        const SizedBox(height: 14),
        // Swapped balanced glass buttons: Left = `取消` / `取消定时`, Right = `开始计时`
        Row(
          children: [
            Expanded(
              child: WindChimeTactileButton(
                useGlassContainer: true,
                width: double.infinity,
                height: 44,
                padding: const EdgeInsets.symmetric(horizontal: 14),
                borderRadius: BorderRadius.circular(22),
                onTap: timerState.active
                    ? () => unawaited(_cancelTimer())
                    : () =>
                          ref.read(shellNavigationProvider.notifier).closeModal(),
                builder: (_, fg, _) => Text(
                  timerState.active ? l10n.cancelTimer : l10n.cancel,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                    color: timerState.active ? glass.warningColor : fg,
                  ),
                ),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: RepaintBoundary(
                child: AnimatedBuilder(
                  animation: _startGlowCtrl,
                  builder: (context, child) => CustomPaint(
                    key: const ValueKey<String>(
                      'sleep_timer_start_accent_ring',
                    ),
                    foregroundPainter: _AccentFlowBorderPainter(
                      progress: _startGlowCtrl.value,
                      accentColor: glass.accentColor,
                      radius: 22,
                    ),
                    child: child,
                  ),
                  child: WindChimeTactileButton(
                    useGlassContainer: true,
                    width: double.infinity,
                    height: 44,
                    padding: const EdgeInsets.symmetric(horizontal: 14),
                    borderRadius: BorderRadius.circular(22),
                    onTap: () => unawaited(_confirmTimer(l10n)),
                    builder: (_, _, _) => Text(
                      l10n.startTimer,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w700,
                        color: glass.accentColor,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 16),
        // Persisted recessed toggle + label (`sleep_timer_checkbox`)
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            WindChimeGlassToggle(
              value: stopAfterCurrent,
              onChanged: (v) {
                WindChimeHaptics.tap();
                unawaited(
                  ref
                      .read(uiPrefsProvider.notifier)
                      .setSleepStopAfterCurrent(v),
                );
              },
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
    );

    final anim = widget.animation;
    final origin = widget.originRect;

    return Positioned.fill(
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => ref.read(shellNavigationProvider.notifier).closeModal(),
        child: LayoutBuilder(
          builder: (context, constraints) {
            if (anim == null || origin == null || origin.isEmpty) {
              return TweenAnimationBuilder<double>(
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
                          horizontal: 22,
                          vertical: 24,
                        ),
                        child: cardContent,
                      ),
                    ),
                  ),
                ),
              );
            }

            final screenW = constraints.maxWidth;
            final screenH = constraints.maxHeight;
            final targetW = math.min(312.0, screenW - 36.0);
            final targetH = math.min(
              timerState.active ? 462.0 : 434.0,
              screenH - 48.0,
            );
            final targetRect = Rect.fromCenter(
              center: Offset(screenW * 0.5, screenH * 0.5),
              width: targetW,
              height: targetH,
            );

            return AnimatedBuilder(
              animation: anim,
              builder: (context, _) {
                final rawT = anim.value.clamp(0.0, 1.0);
                final isReversing = anim.status == AnimationStatus.reverse;
                // Refined button-to-plate morph:
                // - Center trajectory uses zero-overshoot `easeOutCubic` so closing NEVER
                //   yanks the button/icon past its resting slot!
                // - Size uses a gentle, restrained liquid-glass bloom (`~2.5%` on open,
                //   soft `<= 3%` in-place cushion on close) instead of violent 8% jelly swing.
                const Cubic gentleOpenBounce = Cubic(0.20, 0.96, 0.34, 1.04);
                const Cubic gentleCloseSettle = Cubic(0.22, 0.96, 0.36, 1.015);
                final double centerT;
                final double sizeT;
                final double sigma;
                final double iconAlpha;
                final double bodyAlpha;

                if (isReversing) {
                  final rev = 1.0 - rawT;
                  centerT = (1.0 - Curves.easeOutCubic.transform(rev)).clamp(
                    0.0,
                    1.0,
                  );
                  sizeT = 1.0 - gentleCloseSettle.transform(rev);
                  sigma = 14.0 * (1.0 - Curves.easeOut.transform(rev));
                  // Fade panel content out cleanly first while plate is still wide
                  bodyAlpha = (1.0 -
                          Curves.easeOut.transform((rev / 0.34).clamp(0.0, 1.0)))
                      .clamp(0.0, 1.0);
                  // Fade centered stopwatch icon cleanly back in as circle reaches rest
                  final iconInT = ((rev - 0.62) / 0.34).clamp(0.0, 1.0);
                  iconAlpha = Curves.easeOut.transform(iconInT);
                } else {
                  centerT = Curves.easeOutCubic.transform(rawT).clamp(0.0, 1.0);
                  sizeT = gentleOpenBounce.transform(rawT);
                  sigma = 14.0 * Curves.easeOut.transform(rawT);
                  final iconExitT = (rawT / 0.22).clamp(0.0, 1.0);
                  iconAlpha = (1.0 - Curves.easeIn.transform(iconExitT))
                      .clamp(0.0, 1.0);
                  bodyAlpha = Curves.easeOut.transform(
                    ((rawT - 0.20) / 0.44).clamp(0.0, 1.0),
                  );
                }

                final curCenter =
                    Offset.lerp(origin.center, targetRect.center, centerT) ??
                    targetRect.center;
                final curW =
                    (lerpDouble(origin.width, targetRect.width, sizeT) ??
                            targetRect.width)
                        .clamp(origin.width * 0.96, targetRect.width * 1.03);
                final curH =
                    (lerpDouble(origin.height, targetRect.height, sizeT) ??
                            targetRect.height)
                        .clamp(origin.height * 0.96, targetRect.height * 1.03);
                final curRect = Rect.fromCenter(
                  center: curCenter,
                  width: curW,
                  height: curH,
                );

                final maxRadius = math.max(0.0, curH * 0.5);
                final curRadius =
                    (lerpDouble(
                              origin.height * 0.5,
                              25.0,
                              centerT,
                            ) ??
                            25.0)
                        .clamp(0.0, maxRadius);

                return Stack(
                  fit: StackFit.expand,
                  children: [
                    // Layer 1: Progressive transparent Gaussian blur strictly BEHIND the morphing plate
                    if (sigma > 0.05)
                      Positioned.fill(
                        child: BackdropFilter(
                          filter: ImageFilter.blur(
                            sigmaX: sigma,
                            sigmaY: sigma,
                          ),
                          child: const ColoredBox(color: Colors.transparent),
                        ),
                      ),

                    // Layer 2: The single circular Sleep Timer button morphing directly into the panel
                    Positioned.fromRect(
                      rect: curRect,
                      child: RepaintBoundary(
                        child: GestureDetector(
                          onTap: () {},
                          child: WindChimeGlassContainer(
                            borderRadius: BorderRadius.circular(curRadius),
                            child: ClipRRect(
                              borderRadius: BorderRadius.circular(curRadius),
                              child: Stack(
                                fit: StackFit.expand,
                                children: [
                                  if (iconAlpha > 0.01)
                                    Center(
                                      child: Opacity(
                                        opacity: iconAlpha,
                                        child: WindChimeIcon(
                                          WindChimeIconData.sleepTimer,
                                          size: 20,
                                          color: timerState.active
                                              ? glass.accentColor
                                              : glass.foregroundStrongColor,
                                        ),
                                      ),
                                    ),
                                  if (bodyAlpha > 0.01)
                                    Opacity(
                                      opacity: bodyAlpha,
                                      child: OverflowBox(
                                        alignment: Alignment.center,
                                        minWidth: targetW,
                                        maxWidth: targetW,
                                        minHeight: targetH,
                                        maxHeight: targetH,
                                        child: SizedBox(
                                          width: targetW,
                                          height: targetH,
                                          child: Center(
                                            child: SingleChildScrollView(
                                              physics:
                                                  const NeverScrollableScrollPhysics(),
                                              padding:
                                                  const EdgeInsets.symmetric(
                                                    horizontal: 22,
                                                    vertical: 24,
                                                  ),
                                              child: cardContent,
                                            ),
                                          ),
                                        ),
                                      ),
                                    ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                );
              },
            );
          },
        ),
      ),
    );
  }

  Widget _buildPresetRow({
    required List<int> presets,
    required int selectedTotalMinutes,
  }) {
    return Row(
      children: [
        for (int i = 0; i < presets.length; i++) ...[
          if (i > 0) const SizedBox(width: 8),
          Expanded(
            child: WindChimeTactileButton(
              useGlassContainer: true,
              width: double.infinity,
              height: 34,
              minTouchSize: 34,
              padding: const EdgeInsets.symmetric(horizontal: 6),
              borderRadius: BorderRadius.circular(17),
              isActive: selectedTotalMinutes == presets[i],
              pressedScale: WindChimeMotion.scaleButtonPress,
              onTap: () => unawaited(_applyQuickPreset(presets[i])),
              builder: (_, fg, _) => Text(
                '${presets[i]}min',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                  color: fg,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ),
          ),
        ],
      ],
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

/// Smoothly rotating SweepGradient accent ring around the primary "开始计时" action pill.
class _AccentFlowBorderPainter extends CustomPainter {
  const _AccentFlowBorderPainter({
    required this.progress,
    required this.accentColor,
    required this.radius,
  });

  final double progress;
  final Color accentColor;
  final double radius;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    final rrect = RRect.fromRectAndRadius(
      rect.deflate(1.0),
      Radius.circular(radius),
    );

    // Subtle constant base ring so the primary CTA reads clearly even at slow shimmer moments.
    final basePaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.4
      ..color = accentColor.withValues(alpha: 0.36);
    canvas.drawRRect(rrect, basePaint);

    // Rotating luminous accent arc
    final shader = SweepGradient(
      colors: [
        accentColor.withValues(alpha: 0.0),
        accentColor.withValues(alpha: 0.28),
        accentColor.withValues(alpha: 0.96),
        Colors.white.withValues(alpha: 0.92),
        accentColor.withValues(alpha: 0.35),
        accentColor.withValues(alpha: 0.0),
      ],
      stops: const [0.0, 0.28, 0.48, 0.54, 0.68, 1.0],
      transform: GradientRotation(progress * math.pi * 2.0),
    ).createShader(rect);

    final glowPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.2
      ..shader = shader;
    canvas.drawRRect(rrect, glowPaint);
  }

  @override
  bool shouldRepaint(covariant _AccentFlowBorderPainter oldDelegate) {
    return oldDelegate.progress != progress ||
        oldDelegate.accentColor != accentColor ||
        oldDelegate.radius != radius;
  }
}
