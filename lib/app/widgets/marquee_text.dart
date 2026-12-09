import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:windchime/app/widgets/feather_mask.dart';

/// Smooth native horizontal marquee that renders zero-overhead `Text` when content fits,
/// and applies soft edge feathering + gentle loop scrolling when text overflows.
class WindChimeMarqueeText extends StatefulWidget {
  const WindChimeMarqueeText({
    super.key,
    required this.text,
    required this.style,
    this.textAlign = TextAlign.left,
    this.featherPreset = WindChimeFeatherPreset.horizontal8,
    this.velocityPxPerSec = 28.0,
    this.pauseDuration = const Duration(milliseconds: 1600),
  });

  final String text;
  final TextStyle style;
  final TextAlign textAlign;
  final WindChimeFeatherPreset featherPreset;
  final double velocityPxPerSec;
  final Duration pauseDuration;

  @override
  State<WindChimeMarqueeText> createState() => _WindChimeMarqueeTextState();
}

class _WindChimeMarqueeTextState extends State<WindChimeMarqueeText> {
  final ScrollController _scrollController = ScrollController();
  Timer? _loopTimer;
  bool _running = false;
  int _generation = 0;

  @override
  void didUpdateWidget(covariant WindChimeMarqueeText oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.text != widget.text) {
      _generation++;
      _loopTimer?.cancel();
      _running = false;
      if (_scrollController.hasClients) {
        _scrollController.jumpTo(0);
      }
    }
  }

  @override
  void dispose() {
    _generation++;
    _loopTimer?.cancel();
    _scrollController.dispose();
    super.dispose();
  }

  void _scheduleLoop(double maxExtent) {
    if (_running || maxExtent <= 4.0) return;
    _running = true;
    final token = _generation;

    Future<void> runCycle() async {
      while (mounted && token == _generation) {
        await Future<void>.delayed(widget.pauseDuration);
        if (!mounted || token != _generation || !_scrollController.hasClients) {
          break;
        }
        final extent = _scrollController.position.maxScrollExtent;
        if (extent <= 2.0) break;
        final travelMs = ((extent / widget.velocityPxPerSec) * 1000)
            .clamp(600, 14000)
            .round();
        try {
          await _scrollController.animateTo(
            extent,
            duration: Duration(milliseconds: travelMs),
            curve: Curves.linear,
          );
        } catch (_) {
          break;
        }
        await Future<void>.delayed(widget.pauseDuration);
        if (!mounted || token != _generation || !_scrollController.hasClients) {
          break;
        }
        try {
          await _scrollController.animateTo(
            0,
            duration: const Duration(milliseconds: 450),
            curve: Curves.easeOut,
          );
        } catch (_) {
          break;
        }
      }
      _running = false;
    }

    _loopTimer?.cancel();
    _loopTimer = Timer(Duration.zero, runCycle);
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final painter = TextPainter(
          text: TextSpan(text: widget.text, style: widget.style),
          maxLines: 1,
          textDirection: Directionality.of(context),
        )..layout();

        final overflows =
            constraints.maxWidth.isFinite &&
            painter.width > constraints.maxWidth - 2;

        if (!overflows) {
          return Text(
            widget.text,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            textAlign: widget.textAlign,
            style: widget.style,
          );
        }

        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && _scrollController.hasClients) {
            _scheduleLoop(_scrollController.position.maxScrollExtent);
          }
        });

        final sidePad =
            widget.featherPreset == WindChimeFeatherPreset.horizontal30
            ? 14.0
            : 6.0;

        return WindChimeFeatherMask(
          preset: widget.featherPreset,
          child: SingleChildScrollView(
            controller: _scrollController,
            scrollDirection: Axis.horizontal,
            physics: const NeverScrollableScrollPhysics(),
            padding: EdgeInsets.symmetric(horizontal: sidePad),
            child: Text(
              widget.text,
              maxLines: 1,
              softWrap: false,
              style: widget.style,
            ),
          ),
        );
      },
    );
  }
}
