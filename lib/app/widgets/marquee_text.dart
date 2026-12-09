import 'package:material_ui/material_ui.dart';
import 'package:windchime/app/widgets/feather_mask.dart';

/// 1:1 original `glass_ui` continuous one-way marquee (`title.css` & `files_slide frame.css`):
///
/// - Renders zero-overhead static `Text` whenever content fits inside available width.
/// - Measures exact rendered width using `MediaQuery.textScalerOf(context)` and merged
///   `DefaultTextStyle` so CJK/bold/scaled fonts never miss overflow detection.
/// - When overflowing, applies soft edge feathering and scrolls continuously right-to-left
///   (`8s linear infinite`, `+115% -> -110%`, zero pause, zero rewind) via a single GPU
///   `Transform.translate` inside an isolated `RepaintBoundary`.
class WindChimeMarqueeText extends StatefulWidget {
  const WindChimeMarqueeText({
    super.key,
    required this.text,
    required this.style,
    this.textAlign = TextAlign.left,
    this.featherPreset = WindChimeFeatherPreset.horizontal8,
    this.cycleDuration = const Duration(seconds: 8),
    this.enabled = true,
  });

  final String text;
  final TextStyle style;
  final TextAlign textAlign;
  final WindChimeFeatherPreset featherPreset;
  final Duration cycleDuration;
  final bool enabled;

  @override
  State<WindChimeMarqueeText> createState() => _WindChimeMarqueeTextState();
}

class _WindChimeMarqueeTextState extends State<WindChimeMarqueeText>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  bool _isAnimating = false;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: widget.cycleDuration,
    );
  }

  @override
  void didUpdateWidget(covariant WindChimeMarqueeText oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.cycleDuration != widget.cycleDuration) {
      _controller.duration = widget.cycleDuration;
    }
    if (oldWidget.text != widget.text) {
      _controller.reset();
      if (_isAnimating) {
        _controller.repeat();
      }
    }
  }

  void _syncAnimation(bool shouldRun) {
    if (shouldRun == _isAnimating) return;
    _isAnimating = shouldRun;
    if (shouldRun) {
      _controller.repeat();
    } else {
      _controller
        ..stop()
        ..value = 0.0;
    }
  }

  @override
  void dispose() {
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
        final double maxW = constraints.maxWidth;
        final bool overflows =
            widget.enabled &&
            !disableAnimations &&
            maxW.isFinite &&
            maxW > 8.0 &&
            textWidth > maxW - 1.0;

        _syncAnimation(overflows);

        if (!overflows) {
          return Text(
            widget.text,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            textAlign: widget.textAlign,
            style: effectiveStyle,
          );
        }

        // Exact CSS `@keyframes marquee`: starts just past right edge (+maxW * 1.08),
        // travels linearly across to completely past left edge (-textWidth * 1.05).
        final double startX = maxW * 1.05;
        final double endX = -(textWidth + maxW * 0.08);
        final double span = startX - endX;

        final Widget staticText = Text(
          widget.text,
          maxLines: 1,
          softWrap: false,
          overflow: TextOverflow.visible,
          style: effectiveStyle,
        );

        return RepaintBoundary(
          child: SizedBox(
            width: maxW,
            child: WindChimeFeatherMask(
              preset: widget.featherPreset,
              child: ClipRect(
                child: AnimatedBuilder(
                  animation: _controller,
                  child: staticText,
                  builder: (context, child) {
                    final dx = startX - (_controller.value * span);
                    return OverflowBox(
                      alignment: Alignment.centerLeft,
                      minWidth: 0,
                      maxWidth: double.infinity,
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
