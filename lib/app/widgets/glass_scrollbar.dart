import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:windchime/app/theme/windchime_glass_theme.dart';
import 'package:windchime/app/theme/windchime_motion.dart';

/// Immutable scroll metrics payload updated via [ValueNotifier] so 120fps scrolling
/// ONLY repaints the lightweight right-edge capsule thumb without rebuilding list trees.
@immutable
class _ScrollbarMetrics {
  const _ScrollbarMetrics({
    this.pixels = 0.0,
    this.maxScrollExtent = 0.0,
    this.viewportDimension = 0.0,
  });

  final double pixels;
  final double maxScrollExtent;
  final double viewportDimension;

  bool get canScroll => maxScrollExtent > 1.0 && viewportDimension > 0.0;

  double get fraction =>
      maxScrollExtent > 0.0 ? (pixels / maxScrollExtent).clamp(0.0, 1.0) : 0.0;
}

/// Pure Native Liquid Glass White-Ring Capsule Scrollbar (`胶囊白圈滑块 / 滑条`):
///
/// - Appears smoothly (`120ms easeOut`) as soon as the user scrolls and fades out cleanly
///   (`320ms easeIn`) `1.1s` after scrolling settles.
/// - Zero 120fps list rebuild overhead: scroll position updates flow through a dedicated
///   `ValueNotifier` inside a `RepaintBoundary`.
/// - Supports direct vertical fast-scrubbing on the right-edge capsule thumb when a
///   [ScrollController] is supplied, expanding smoothly (`7px -> 11px`) with tactile
///   haptic feedback and subtle accent glow — ideal for 674 / 10k / 1M track lists!
class WindChimeGlassScrollbar extends StatefulWidget {
  const WindChimeGlassScrollbar({
    super.key,
    required this.child,
    this.controller,
    this.rightInset = 5.0,
    this.topInset = 12.0,
    this.bottomInset = 18.0,
    this.thumbWidth = 8.0,
    this.hitWidth = 20.0,
    this.minThumbHeight = 44.0,
    this.maxThumbHeight = 116.0,
    this.alwaysShowTrack = false,
  });

  final Widget child;
  final ScrollController? controller;
  final double rightInset;
  final double topInset;
  final double bottomInset;
  final double thumbWidth;
  final double hitWidth;
  final double minThumbHeight;
  final double maxThumbHeight;
  final bool alwaysShowTrack;

  @override
  State<WindChimeGlassScrollbar> createState() =>
      _WindChimeGlassScrollbarState();
}

class _WindChimeGlassScrollbarState extends State<WindChimeGlassScrollbar> {
  final ValueNotifier<_ScrollbarMetrics> _metrics = ValueNotifier(
    const _ScrollbarMetrics(),
  );

  bool _visible = false;
  bool _dragging = false;
  Timer? _fadeOutTimer;
  double _dragStartLocalY = 0.0;
  double _dragStartPixels = 0.0;

  @override
  void dispose() {
    _fadeOutTimer?.cancel();
    _metrics.dispose();
    super.dispose();
  }

  void _revealTemporarily() {
    _fadeOutTimer?.cancel();
    if (!_visible && mounted) {
      setState(() => _visible = true);
    }
    if (!_dragging) {
      _fadeOutTimer = Timer(const Duration(milliseconds: 1100), () {
        if (mounted && !_dragging && _visible) {
          setState(() => _visible = false);
        }
      });
    }
  }

  void _commitMetrics(_ScrollbarMetrics next, {required bool reveal}) {
    _metrics.value = next;
    if (!next.canScroll) {
      if (_visible && !_dragging && mounted) {
        _fadeOutTimer?.cancel();
        setState(() => _visible = false);
      }
      return;
    }
    if (reveal) {
      _revealTemporarily();
    }
  }

  bool _onScrollNotification(ScrollNotification notification) {
    if (notification.depth != 0 || notification.metrics.axis != Axis.vertical) {
      return false;
    }
    final m = notification.metrics;
    final next = _ScrollbarMetrics(
      pixels: m.pixels,
      maxScrollExtent: m.maxScrollExtent,
      viewportDimension: m.viewportDimension,
    );
    final bool shouldReveal =
        notification is ScrollStartNotification ||
        notification is ScrollUpdateNotification ||
        notification is OverscrollNotification ||
        notification is ScrollEndNotification;

    // Defer safely if Flutter dispatches a ScrollEndNotification synchronously inside
    // RenderViewport.performLayout (e.g. when Queue handle locks scroll physics).
    final phase = SchedulerBinding.instance.schedulerPhase;
    if (phase == SchedulerPhase.persistentCallbacks ||
        phase == SchedulerPhase.midFrameMicrotasks) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _commitMetrics(next, reveal: shouldReveal);
      });
      return false;
    }

    _commitMetrics(next, reveal: shouldReveal);
    return false;
  }

  void _onDragStart(DragStartDetails details) {
    final ctrl = widget.controller;
    if (ctrl == null || ctrl.positions.length != 1) return;
    final pos = ctrl.position;
    if (pos.maxScrollExtent <= 0) return;

    _fadeOutTimer?.cancel();
    HapticFeedback.selectionClick();
    _dragStartLocalY = details.localPosition.dy;
    _dragStartPixels = pos.pixels;
    setState(() {
      _dragging = true;
      _visible = true;
    });
  }

  void _onDragUpdate(DragUpdateDetails details, double trackHeight) {
    final ctrl = widget.controller;
    if (ctrl == null || ctrl.positions.length != 1) return;
    final pos = ctrl.position;
    final maxExtent = pos.maxScrollExtent;
    if (maxExtent <= 0 || trackHeight <= 0) return;

    final m = _metrics.value;
    final thumbHeight = _computeThumbHeight(m, trackHeight);
    final travel = math.max(1.0, trackHeight - thumbHeight);
    final deltaY = details.localPosition.dy - _dragStartLocalY;
    final nextPixels = (_dragStartPixels + (deltaY / travel) * maxExtent).clamp(
      0.0,
      maxExtent,
    );
    ctrl.jumpTo(nextPixels);
    _metrics.value = _ScrollbarMetrics(
      pixels: nextPixels,
      maxScrollExtent: maxExtent,
      viewportDimension: pos.viewportDimension,
    );
  }

  void _onDragEnd() {
    if (!_dragging) return;
    setState(() => _dragging = false);
    _revealTemporarily();
  }

  double _computeThumbHeight(_ScrollbarMetrics m, double trackHeight) {
    if (!m.canScroll || trackHeight <= 0) return widget.minThumbHeight;
    final totalContent = m.maxScrollExtent + m.viewportDimension;
    final raw = (m.viewportDimension / totalContent) * trackHeight;
    final maxH = math.min(widget.maxThumbHeight, trackHeight * 0.45);
    final minH = math.min(widget.minThumbHeight, maxH);
    return raw.clamp(minH, maxH);
  }

  @override
  Widget build(BuildContext context) {
    final glass = WindChimeGlassTheme.of(context);
    final bool interactive = widget.controller != null && _visible;

    return NotificationListener<ScrollNotification>(
      onNotification: _onScrollNotification,
      child: Stack(
        fit: StackFit.expand,
        children: [
          widget.child,

          // Right-edge floating Liquid Glass white-ring capsule scrollbar
          Positioned(
            top: widget.topInset,
            bottom: widget.bottomInset,
            right: 0,
            width: widget.hitWidth,
            child: IgnorePointer(
              ignoring: !interactive,
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final trackHeight = constraints.maxHeight;
                  if (trackHeight <= widget.minThumbHeight) {
                    return const SizedBox.shrink();
                  }

                  return GestureDetector(
                    behavior: HitTestBehavior.translucent,
                    onVerticalDragStart: _onDragStart,
                    onVerticalDragUpdate: (d) => _onDragUpdate(d, trackHeight),
                    onVerticalDragEnd: (_) => _onDragEnd(),
                    onVerticalDragCancel: _onDragEnd,
                    child: AnimatedOpacity(
                      opacity: _visible ? 1.0 : 0.0,
                      duration: _visible
                          ? const Duration(milliseconds: 120)
                          : const Duration(milliseconds: 320),
                      curve: _visible ? Curves.easeOut : Curves.easeIn,
                      child: RepaintBoundary(
                        child: ValueListenableBuilder<_ScrollbarMetrics>(
                          valueListenable: _metrics,
                          builder: (context, m, _) {
                            if (!m.canScroll) {
                              return const SizedBox.shrink();
                            }
                            final thumbH = _computeThumbHeight(m, trackHeight);
                            final travel = math.max(0.0, trackHeight - thumbH);
                            final thumbTop = m.fraction * travel;
                            final double activeW = _dragging
                                ? widget.thumbWidth + 3.5
                                : widget.thumbWidth;
                            final Color ringColor = glass.isLightCover
                                ? Colors.white.withValues(alpha: 0.96)
                                : Colors.white.withValues(alpha: 0.88);
                            final Color fillColor = _dragging
                                ? glass.accentColor.withValues(alpha: 0.34)
                                : (glass.isLightCover
                                      ? Colors.white.withValues(alpha: 0.24)
                                      : Colors.white.withValues(alpha: 0.14));

                            return Stack(
                              clipBehavior: Clip.none,
                              children: [
                                // Optional ultra-subtle glass rail when dragging
                                if (widget.alwaysShowTrack || _dragging)
                                  Positioned(
                                    top: 0,
                                    bottom: 0,
                                    right:
                                        widget.rightInset +
                                        (activeW - 2.0) * 0.5,
                                    width: 2.0,
                                    child: DecoratedBox(
                                      decoration: BoxDecoration(
                                        color: glass.isLightCover
                                            ? Colors.black.withValues(
                                                alpha: 0.08,
                                              )
                                            : Colors.white.withValues(
                                                alpha: 0.14,
                                              ),
                                        borderRadius: BorderRadius.circular(1),
                                      ),
                                    ),
                                  ),

                                // Capsule white-ring liquid glass thumb (`胶囊白圈`)
                                Positioned(
                                  top: thumbTop,
                                  right: widget.rightInset,
                                  child: AnimatedContainer(
                                    duration: WindChimeMotion.fast,
                                    curve: WindChimeMotion.jelly,
                                    width: activeW,
                                    height: thumbH,
                                    decoration: BoxDecoration(
                                      color: fillColor,
                                      borderRadius: BorderRadius.circular(
                                        activeW * 0.5,
                                      ),
                                      border: Border.all(
                                        color: ringColor,
                                        width: _dragging ? 2.0 : 1.8,
                                      ),
                                      boxShadow: [
                                        BoxShadow(
                                          color: Colors.black.withValues(
                                            alpha: glass.isLightCover
                                                ? 0.22
                                                : 0.30,
                                          ),
                                          blurRadius: 5.5,
                                          spreadRadius: 0.2,
                                        ),
                                        BoxShadow(
                                          color: Colors.white.withValues(
                                            alpha: glass.isLightCover
                                                ? 0.65
                                                : 0.35,
                                          ),
                                          blurRadius: 3,
                                          blurStyle: BlurStyle.inner,
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                              ],
                            );
                          },
                        ),
                      ),
                    ),
                  );
                },
              ),
            ),
          ),
        ],
      ),
    );
  }
}
