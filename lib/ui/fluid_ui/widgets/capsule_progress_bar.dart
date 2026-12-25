import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:windchime/core/l10n/windchime_l10n.dart';
import 'package:windchime/core/platform/platform_bridge.dart';
import 'package:windchime/core/state/windchime_state.dart';
import 'package:windchime/src/rust/api/dto.dart';
import 'package:windchime/ui/fluid_ui/theme/windchime_glass_theme.dart';
import 'package:windchime/ui/fluid_ui/theme/windchime_motion.dart';
import 'package:windchime/ui/fluid_ui/widgets/glass_container.dart';
import 'package:windchime/ui/fluid_ui/widgets/racing_chevrons.dart';

/// Formats the compact center audio brief displayed on the Player progress bar (W37 #9 / W40 #4):
/// e.g. `44.1kHz 32bit >>> Speaker` (device name strictly truncated to 10 characters + `…`).
String formatProgressAudioBrief({
  required TrackDetailDto? track,
  required AudioDiagnosticsDto? diagnostics,
  required AudioOutputRouteInfo? route,
  required WindChimeL10n l10n,
}) {
  final srHz = diagnostics?.actualOutputSampleRateHz ??
      diagnostics?.sourceSampleRateHz ??
      track?.sampleRateHz ??
      0;
  final srText = srHz > 0
      ? '${(srHz / 1000.0).toStringAsFixed(srHz % 1000 == 0 ? 0 : 1)}kHz'
      : '--kHz';
  final bits = track != null && track.bitDepth > 0 ? track.bitDepth : 32;
  final rawDevice = route != null && route.deviceName.trim().isNotEmpty
      ? route.deviceName.trim()
      : l10n.routeSpeaker;
  final runes = rawDevice.runes.toList(growable: false);
  final deviceText =
      runes.length > 10 ? '${String.fromCharCodes(runes.take(10))}…' : rawDevice;
  return '$srText ${bits}bit >>> $deviceText';
}

/// 1:1 original `glass_ui` Symmetric Double-Capsule Liquid Progress Bar with W37 upgrades:
///
/// - 100% opaque `active_color` liquid fill with symmetric double-capsule geometry
///   (`width: 2*ratio*W, left: -ratio*W`) so even 0.1% progress stays full and rounded.
/// - Supports 3 drag modes (`absolute` / `relative` / `hybrid` default):
///   - `absolute`: jumps immediately to finger position on touch down & drag.
///   - `relative`: scrubs relative to initial position without jumping on touch down.
///   - `hybrid` (default): stationary quick tap jumps absolutely; horizontal drag scrubs relatively.
/// - Supports `350ms` stationary (`< 8px` move) long-press callback for PowerAmp-style
///   audio pipeline inspection without accidentally triggering a seek!
class WindChimeCapsuleProgressBar extends StatefulWidget {
  const WindChimeCapsuleProgressBar({
    super.key,
    required this.positionMs,
    required this.durationMs,
    this.onSeekCommit,
    this.onScrubStart,
    this.onScrubUpdate,
    this.onScrubCancel,
    this.onLongPress,
    this.dragMode = ProgressDragMode.hybrid,
    this.centerLabel,
    this.animateChevrons = true,
    this.height = 25.0,
    this.showTimeLabels = true,
    this.interactive = true,
  });

  final int positionMs;
  final int durationMs;
  final ValueChanged<int>? onSeekCommit;
  final VoidCallback? onScrubStart;
  final ValueChanged<int>? onScrubUpdate;
  final VoidCallback? onScrubCancel;
  final VoidCallback? onLongPress;
  final ProgressDragMode dragMode;
  final String? centerLabel;
  final bool animateChevrons;
  final double height;
  final bool showTimeLabels;
  final bool interactive;

  @override
  State<WindChimeCapsuleProgressBar> createState() =>
      _WindChimeCapsuleProgressBarState();
}

class _WindChimeCapsuleProgressBarState
    extends State<WindChimeCapsuleProgressBar> {
  static const double _moveSlopPx = 8.0;
  static const Duration _longPressDelay = Duration(milliseconds: 350);

  bool _dragging = false;
  bool _pressing = false;
  bool _movedBeyondSlop = false;
  bool _longPressFired = false;
  double? _dragRatio;
  double _downDx = 0.0;
  Offset? _downPos;
  double _dragStartRatio = 0.0;
  bool _animateGlide = false;
  Timer? _glideTimer;
  Timer? _longPressTimer;
  int? _activePointer;

  @override
  void didUpdateWidget(covariant WindChimeCapsuleProgressBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    // Exact `update.js:71-76`: smooth 100ms ease retract when resetting to 0 on track switch
    if (widget.positionMs == 0 && oldWidget.positionMs > 0 && !_dragging) {
      _triggerTransientGlide();
    }
  }

  @override
  void dispose() {
    _glideTimer?.cancel();
    _longPressTimer?.cancel();
    if (_dragging) {
      _dragging = false;
      widget.onScrubCancel?.call();
    }
    super.dispose();
  }

  void _triggerTransientGlide() {
    _glideTimer?.cancel();
    setState(() => _animateGlide = true);
    _glideTimer = Timer(const Duration(milliseconds: 100), () {
      if (!mounted) return;
      setState(() => _animateGlide = false);
    });
  }

  double get _currentRatio {
    if (widget.durationMs <= 0) return 0.0;
    return (widget.positionMs / widget.durationMs).clamp(0.0, 1.0);
  }

  double get _effectiveRatio {
    if (_dragging && _dragRatio != null) return _dragRatio!;
    return _currentRatio;
  }

  int get _effectivePositionMs {
    if (_dragging && _dragRatio != null && widget.durationMs > 0) {
      return (_dragRatio! * widget.durationMs).round();
    }
    return widget.positionMs;
  }

  void _applyRatio(double nextRatio) {
    final clamped = nextRatio.clamp(0.0, 1.0);
    setState(() {
      _dragging = true;
      _dragRatio = clamped;
    });
    if (widget.durationMs > 0) {
      widget.onScrubUpdate?.call((clamped * widget.durationMs).round());
    }
  }

  Widget _buildCenterAudioLabel(String centerText, WindChimeGlassTheme glass) {
    final textStyle = TextStyle(
      fontSize: 9.5,
      fontWeight: FontWeight.w600,
      color: glass.foregroundColor,
      shadows: glass.adaptiveTextShadows,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    const sep = ' >>> ';
    final idx = centerText.indexOf(sep);
    if (idx <= 0) {
      return Text(
        centerText,
        textAlign: TextAlign.center,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: textStyle,
      );
    }
    final left = centerText.substring(0, idx);
    final right = centerText.substring(idx + sep.length);
    return Semantics(
      label: centerText,
      excludeSemantics: true,
      child: Center(
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Flexible(
              child: Text(
                left,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: textStyle,
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 5),
              child: WindChimeRacingChevrons(
                direction: AxisDirection.right,
                color: glass.foregroundColor,
                size: 8.5,
                animate: widget.animateChevrons,
              ),
            ),
            Flexible(
              child: Text(
                right,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: textStyle,
              ),
            ),
          ],
        ),
      ),
    );
  }

  void _resetPointerState() {
    _longPressTimer?.cancel();
    _longPressTimer = null;
    _activePointer = null;
    _downPos = null;
    _pressing = false;
    _movedBeyondSlop = false;
    _longPressFired = false;
    _dragging = false;
    _dragRatio = null;
  }

  @override
  Widget build(BuildContext context) {
    final glass = WindChimeGlassTheme.of(context);
    final ratio = _effectiveRatio;
    final radius = widget.height * 0.5;
    final borderRadius = BorderRadius.circular(radius);
    final centerText = widget.centerLabel?.trim();
    final hasCenterLabel = centerText != null && centerText.isNotEmpty;

    return LayoutBuilder(
      builder: (context, constraints) {
        final barWidth = constraints.maxWidth;

        Widget bar = AnimatedScale(
          scale: (_pressing || _dragging)
              ? WindChimeMotion.scaleProgressFocus
              : 1.0,
          duration: WindChimeMotion.standard,
          curve: WindChimeMotion.jelly,
          child: RepaintBoundary(
            child: WindChimeGlassContainer(
              height: widget.height,
              borderRadius: borderRadius,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  TweenAnimationBuilder<double>(
                    tween: Tween<double>(end: ratio),
                    duration: _animateGlide
                        ? const Duration(milliseconds: 100)
                        : Duration.zero,
                    curve: Curves.ease,
                    builder: (_, animatedRatio, _) => CustomPaint(
                      painter: _DoubleCapsuleLiquidPainter(
                        ratio: animatedRatio,
                        // Exact `player_controller.css`: 100% opaque `active_color`
                        fillColor: glass.accentColor,
                        radius: radius,
                      ),
                    ),
                  ),
                  if (widget.showTimeLabels || hasCenterLabel)
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 10),
                      child: Row(
                        children: [
                          if (widget.showTimeLabels)
                            Text(
                              formatDurationMs(_effectivePositionMs),
                              style: TextStyle(
                                fontSize: 10,
                                fontWeight: FontWeight.w700,
                                color: glass.foregroundStrongColor,
                                fontFeatures: const [
                                  FontFeature.tabularFigures(),
                                ],
                              ),
                            ),
                          if (hasCenterLabel)
                            Expanded(
                              child: Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 6,
                                ),
                                child: _buildCenterAudioLabel(
                                  centerText,
                                  glass,
                                ),
                              ),
                            )
                          else
                            const Spacer(),
                          if (widget.showTimeLabels)
                            Text(
                              formatDurationMs(widget.durationMs),
                              style: TextStyle(
                                fontSize: 10,
                                fontWeight: FontWeight.w700,
                                color: glass.foregroundStrongColor,
                                fontFeatures: const [
                                  FontFeature.tabularFigures(),
                                ],
                              ),
                            ),
                        ],
                      ),
                    ),
                ],
              ),
            ),
          ),
        );

        if (!widget.interactive) return bar;

        return Listener(
          behavior: HitTestBehavior.opaque,
          onPointerDown: (e) {
            if (_activePointer != null) return;
            _activePointer = e.pointer;
            _downPos = e.position;
            _downDx = e.localPosition.dx;
            _dragStartRatio = _currentRatio;
            _movedBeyondSlop = false;
            _longPressFired = false;
            setState(() => _pressing = true);

            _longPressTimer?.cancel();
            if (widget.onLongPress != null) {
              _longPressTimer = Timer(_longPressDelay, () {
                if (!mounted ||
                    _activePointer != e.pointer ||
                    _movedBeyondSlop) {
                  return;
                }
                _longPressFired = true;
                final wasDragging = _dragging;
                setState(() {
                  _pressing = false;
                  _dragging = false;
                  _dragRatio = null;
                });
                if (wasDragging) {
                  widget.onScrubCancel?.call();
                }
                widget.onLongPress?.call();
              });
            }

            if (widget.dragMode == ProgressDragMode.absolute && barWidth > 0) {
              _triggerTransientGlide();
              widget.onScrubStart?.call();
              _applyRatio(e.localPosition.dx / barWidth);
            }
          },
          onPointerMove: (e) {
            if (_activePointer != e.pointer || _longPressFired) return;
            if (!_movedBeyondSlop && _downPos != null) {
              if ((e.position - _downPos!).distance >= _moveSlopPx) {
                _movedBeyondSlop = true;
                _longPressTimer?.cancel();
                _longPressTimer = null;
                if (!_dragging) {
                  widget.onScrubStart?.call();
                }
              }
            }
            if (!_movedBeyondSlop || barWidth <= 0) return;

            final double nextRatio = switch (widget.dragMode) {
              ProgressDragMode.absolute => e.localPosition.dx / barWidth,
              ProgressDragMode.relative || ProgressDragMode.hybrid =>
                _dragStartRatio + ((e.localPosition.dx - _downDx) / barWidth),
            };
            _applyRatio(nextRatio);
          },
          onPointerUp: (e) {
            if (_activePointer != e.pointer) return;
            final bool longPressed = _longPressFired;
            final bool moved = _movedBeyondSlop;
            final double? draggedRatio = _dragRatio;
            final double upDx = e.localPosition.dx;
            setState(_resetPointerState);

            if (longPressed || widget.durationMs <= 0 || barWidth <= 0) return;

            if (moved && draggedRatio != null) {
              widget.onSeekCommit?.call(
                (draggedRatio * widget.durationMs).round(),
              );
              return;
            }

            // Stationary tap (before 350ms long-press):
            if (widget.dragMode == ProgressDragMode.hybrid ||
                widget.dragMode == ProgressDragMode.absolute) {
              _triggerTransientGlide();
              final tapRatio = (upDx / barWidth).clamp(0.0, 1.0);
              widget.onSeekCommit?.call((tapRatio * widget.durationMs).round());
            }
          },
          onPointerCancel: (e) {
            if (_activePointer != e.pointer) return;
            final wasDragging = _dragging;
            setState(_resetPointerState);
            if (wasDragging) {
              widget.onScrubCancel?.call();
            }
          },
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 48),
            child: Center(child: bar),
          ),
        );
      },
    );
  }
}

class _DoubleCapsuleLiquidPainter extends CustomPainter {
  const _DoubleCapsuleLiquidPainter({
    required this.ratio,
    required this.fillColor,
    required this.radius,
  });

  final double ratio;
  final Color fillColor;
  final double radius;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty || ratio <= 0.0001) return;
    final outerRRect = RRect.fromRectAndRadius(
      Offset.zero & size,
      Radius.circular(radius),
    );
    canvas.save();
    canvas.clipRRect(outerRRect);

    // Exact CSS double-capsule geometry (`width: ratio*2*W, left: -ratio*W`):
    // left = -ratio*W, right = +ratio*W -> rounded right meniscus even at 0.1%!
    final clamped = ratio.clamp(0.0, 1.0);
    final fillRight = clamped * size.width;
    final liquidRect = Rect.fromLTRB(-fillRight, 0, fillRight, size.height);
    final liquidRRect = RRect.fromRectAndRadius(
      liquidRect,
      Radius.circular(radius),
    );

    final fillPaint = Paint()
      ..color = fillColor
      ..isAntiAlias = true;
    canvas.drawRRect(liquidRRect, fillPaint);

    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _DoubleCapsuleLiquidPainter oldDelegate) {
    return oldDelegate.ratio != ratio ||
        oldDelegate.fillColor != fillColor ||
        oldDelegate.radius != radius;
  }
}
