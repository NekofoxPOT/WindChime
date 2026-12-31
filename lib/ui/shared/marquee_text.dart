import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:windchime/ui/shared/feather_mask.dart';

/// Seamless continuous one-way liquid-glass marquee for Player, Queue, and Library titles:
///
/// - Renders zero-overhead static `Text` whenever content fits inside available width.
/// - Measures exact rendered width & single-line height using `MediaQuery.textScalerOf(context)`
///   and merged `DefaultTextStyle` so CJK/bold/scaled fonts never miss overflow detection and
///   never collapse or hide sibling artist lines inside unbounded `Column` rows.
/// - When overflowing, starts immediately visible at `dx = 0` (zero blank leading gap!) and
///   loops seamlessly `[text] + gap + [text]` at a comfortable constant reading speed (~36 px/s)
///   inside an isolated GPU `RepaintBoundary`.
/// - Optional [startDelay] holds text steady at `dx = 0` after mount or text changes so
///   vertical track-switch reels complete smoothly before horizontal scrolling begins.
class WindChimeMarqueeText extends StatefulWidget {
  const WindChimeMarqueeText({
    super.key,
    required this.text,
    required this.style,
    this.textAlign = TextAlign.left,
    this.featherPreset = WindChimeFeatherPreset.horizontal8,
    this.pixelsPerSecond = 36.0,
    this.enabled = true,
    this.alwaysScroll = false,
    this.startDelay = Duration.zero,
  });

  final String text;
  final TextStyle style;
  final TextAlign textAlign;
  final WindChimeFeatherPreset featherPreset;
  final double pixelsPerSecond;
  final bool enabled;
  final bool alwaysScroll;
  final Duration startDelay;

  @override
  State<WindChimeMarqueeText> createState() => _WindChimeMarqueeTextState();
}

class _WindChimeMarqueeTextState extends State<WindChimeMarqueeText>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  bool _isAnimating = false;
  bool _waitingStartDelay = false;
  Timer? _startDelayTimer;
  Duration _pendingTargetDuration = const Duration(seconds: 8);

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(seconds: 8),
    );
    if (widget.startDelay > Duration.zero) {
      _armStartDelay();
    }
  }

  void _armStartDelay() {
    _startDelayTimer?.cancel();
    _waitingStartDelay = true;
    _isAnimating = false;
    _controller
      ..stop()
      ..value = 0.0;
    _startDelayTimer = Timer(widget.startDelay, () {
      if (!mounted) return;
      _waitingStartDelay = false;
      if (_isAnimating) {
        _controller.duration = _pendingTargetDuration;
        _controller.repeat(
          min: 0.0,
          max: 1.0,
          period: _pendingTargetDuration,
        );
      }
    });
  }

  @override
  void didUpdateWidget(covariant WindChimeMarqueeText oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.text != widget.text) {
      if (widget.startDelay > Duration.zero) {
        _armStartDelay();
      } else {
        _controller.value = 0.0;
        if (_isAnimating) {
          _controller.repeat(
            min: 0.0,
            max: 1.0,
            period: _controller.duration,
          );
        }
      }
    }
  }

  void _syncAnimation(bool shouldRun, Duration targetDuration) {
    _pendingTargetDuration = targetDuration;
    if (shouldRun) {
      if (_waitingStartDelay) {
        _isAnimating = true;
        return;
      }
      final durationChanged = _controller.duration != targetDuration;
      if (!_isAnimating || durationChanged) {
        final prevProgress = _isAnimating ? _controller.value : 0.0;
        _isAnimating = true;
        _controller.duration = targetDuration;
        if (durationChanged && prevProgress > 0.0 && prevProgress < 1.0) {
          // Preserve phase without stopping the repeat ticker!
          _controller.value = prevProgress;
        }
        _controller.repeat(min: 0.0, max: 1.0, period: targetDuration);
      }
    } else if (_isAnimating) {
      _isAnimating = false;
      _controller
        ..stop()
        ..value = 0.0;
    }
  }

  @override
  void dispose() {
    _startDelayTimer?.cancel();
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final TextStyle effectiveStyle =
        DefaultTextStyle.of(context).style.merge(widget.style);
    final TextScaler textScaler = MediaQuery.textScalerOf(context);
    final bool disableAnimations = MediaQuery.disableAnimationsOf(context);

    return LayoutBuilder(
      builder: (context, constraints) {
        final painter = TextPainter(
          text: TextSpan(text: widget.text, style: effectiveStyle),
          maxLines: 1,
          textDirection: Directionality.of(context),
          textScaler: textScaler,
        )..layout();

        final double textWidth = painter.width;
        final double textHeight = painter.height.ceilToDouble();
        final double maxW = constraints.maxWidth;
        final bool shouldScroll =
            widget.enabled &&
            !disableAnimations &&
            maxW.isFinite &&
            maxW > 8.0 &&
            (widget.alwaysScroll || textWidth > maxW - 1.0);

        final double gap = widget.alwaysScroll
            ? math.max(32.0, maxW.isFinite ? maxW * 0.42 : 36.0)
            : math.max(40.0, maxW.isFinite ? maxW * 0.24 : 40.0);
        final double cycleDistance = textWidth + gap;
        final double speed = widget.pixelsPerSecond.clamp(16.0, 120.0);
        final Duration targetDuration = Duration(
          milliseconds: ((cycleDistance / speed) * 1000.0).round().clamp(
            2600,
            24000,
          ),
        );

        _syncAnimation(shouldScroll, targetDuration);

        if (!shouldScroll) {
          return Text(
            widget.text,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            textAlign: widget.textAlign,
            style: effectiveStyle,
          );
        }

        final Widget staticText = Text(
          widget.text,
          maxLines: 1,
          softWrap: false,
          overflow: TextOverflow.visible,
          style: effectiveStyle,
        );

        final Widget seamlessTrack = Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            staticText,
            SizedBox(width: gap),
            staticText,
          ],
        );

        // Pin exact single-line `height: textHeight` so `OverflowBox` inside an
        // unbounded `Column` (Queue/Library track rows) NEVER collapses to 0 or
        // pushes sibling artist text off-screen!
        return RepaintBoundary(
          child: SizedBox(
            width: maxW,
            height: textHeight,
            child: WindChimeFeatherMask(
              preset: widget.featherPreset,
              child: ClipRect(
                child: AnimatedBuilder(
                  animation: _controller,
                  child: seamlessTrack,
                  builder: (context, child) {
                    final dx = -(_controller.value * cycleDistance);
                    return OverflowBox(
                      alignment: Alignment.centerLeft,
                      minWidth: 0,
                      maxWidth: double.infinity,
                      minHeight: textHeight,
                      maxHeight: textHeight,
                      child: Transform.translate(
                        offset: Offset(dx, 0),
                        child: child,
                      ),
                    );
                  },
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}
