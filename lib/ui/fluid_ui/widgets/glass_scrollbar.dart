import 'dart:async';
import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter/scheduler.dart';
import 'package:material_ui/material_ui.dart';
import 'package:windchime/core/platform/windchime_haptics.dart';
import 'package:windchime/ui/fluid_ui/theme/windchime_glass_theme.dart';
import 'package:windchime/ui/fluid_ui/theme/windchime_motion.dart';
import 'package:windchime/ui/fluid_ui/widgets/glass_container.dart';

/// Immutable scroll metrics payload updated via [ValueNotifier] so 120fps scrolling
/// ONLY repaints the lightweight right-edge glass thumb without rebuilding list trees.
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

  double get overscroll {
    if (pixels < 0.0) return -pixels;
    if (pixels > maxScrollExtent) return pixels - maxScrollExtent;
    return 0.0;
  }
}

/// Pure Native Liquid Glass Capsule Scrollbar (`液态玻璃滑块 / 滑条`):
///
/// - Built directly on [WindChimeGlassContainer] (`BackdropFilter` + analytic inner glow
///   + skylight/refraction bevel + 1px glass rim + floating drop shadow) so it shares the
///   exact optical DNA of WindChime's Taskbar, Choice Bar, Cards, and Buttons.
/// - Smooth fade-in (`240ms easeOut`) + horizontal slide-in on scroll start, and smooth
///   fade-out (`360ms easeIn`) `1.15s` after scrolling settles (unmounting `BackdropFilter`
///   at rest for 0 idle GPU cost).
/// - On touch-down or drag, smoothly blooms into a slightly plumper, `accentColor`-infused
///   liquid glass drop (`260ms ease`) with a delicate recessed glass rail fading in behind it.
/// - Soft rubber-band compression at top/bottom overscroll limits (`限位`).
class WindChimeGlassScrollbar extends StatefulWidget {
  const WindChimeGlassScrollbar({
    super.key,
    required this.child,
    this.controller,
    this.rightInset = 3.5,
    this.topInset = 12.0,
    this.bottomInset = 18.0,
    this.thumbWidth = 11.0,
    this.hitWidth = 22.0,
    this.minThumbHeight = 48.0,
    this.maxThumbHeight = 118.0,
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

  @override
  State<WindChimeGlassScrollbar> createState() =>
      _WindChimeGlassScrollbarState();
}

class _WindChimeGlassScrollbarState extends State<WindChimeGlassScrollbar> {
  final ValueNotifier<_ScrollbarMetrics> _metrics = ValueNotifier(
    const _ScrollbarMetrics(),
  );

  bool _visible = false;
  bool _backdropMounted = false;
  bool _pressed = false;
  bool _dragging = false;
  bool _hasValidMetrics = false;
  Timer? _fadeOutTimer;
  Timer? _backdropUnmountTimer;
  double _dragStartLocalY = 0.0;
  double _dragStartPixels = 0.0;

  bool get _active => _pressed || _dragging;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _syncInitialMetricsFromController();
    });
  }

  @override
  void dispose() {
    _fadeOutTimer?.cancel();
    _backdropUnmountTimer?.cancel();
    _metrics.dispose();
    super.dispose();
  }

  void _syncInitialMetricsFromController() {
    final ctrl = widget.controller;
    if (ctrl == null || ctrl.positions.length != 1) return;
    final pos = ctrl.position;
    if (pos.hasContentDimensions && pos.maxScrollExtent > 1.0) {
      _metrics.value = _ScrollbarMetrics(
        pixels: pos.pixels,
        maxScrollExtent: pos.maxScrollExtent,
        viewportDimension: pos.viewportDimension,
      );
      _hasValidMetrics = true;
    }
  }

  void _setVisible(bool next) {
    if (next) {
      _backdropUnmountTimer?.cancel();
      _backdropUnmountTimer = null;
      if (!_visible || !_backdropMounted) {
        setState(() {
          _visible = true;
          _backdropMounted = true;
        });
      }
    } else if (_visible) {
      setState(() => _visible = false);
      _backdropUnmountTimer?.cancel();
      _backdropUnmountTimer = Timer(const Duration(milliseconds: 380), () {
        _backdropUnmountTimer = null;
        if (mounted && !_visible && _backdropMounted) {
          setState(() => _backdropMounted = false);
        }
      });
    }
  }

  void _scheduleHide() {
    _fadeOutTimer?.cancel();
    if (_active) return;
    _fadeOutTimer = Timer(const Duration(milliseconds: 1150), () {
      if (mounted && !_active && _visible) {
        _setVisible(false);
      }
    });
  }

  void _revealTemporarily() {
    _fadeOutTimer?.cancel();
    _setVisible(true);
    _scheduleHide();
  }

  void _commitMetrics(_ScrollbarMetrics next, {required bool reveal}) {
    if (next.canScroll) {
      _metrics.value = next;
      _hasValidMetrics = true;
      if (reveal) {
        _revealTemporarily();
      }
    } else if (!_active && _visible && mounted) {
      _fadeOutTimer?.cancel();
      _setVisible(false);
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

  void _onPointerDown(PointerDownEvent _) {
    if (!_visible) return;
    _fadeOutTimer?.cancel();
    WindChimeHaptics.tick();
    if (!_pressed && mounted) {
      setState(() => _pressed = true);
    }
  }

  void _onPointerEnd() {
    if (_pressed && mounted) {
      setState(() => _pressed = false);
    }
    if (!_dragging) {
      _scheduleHide();
    }
  }

  void _onDragStart(DragStartDetails details) {
    final ctrl = widget.controller;
    if (ctrl == null || ctrl.positions.length != 1) return;
    final pos = ctrl.position;
    if (pos.maxScrollExtent <= 0) return;

    _fadeOutTimer?.cancel();
    _backdropUnmountTimer?.cancel();
    if (!_pressed) {
      WindChimeHaptics.tick();
    }
    _dragStartLocalY = details.localPosition.dy;
    _dragStartPixels = pos.pixels;
    setState(() {
      _pressed = true;
      _dragging = true;
      _visible = true;
      _backdropMounted = true;
    });
  }

  void _onDragUpdate(DragUpdateDetails details, double trackHeight) {
    final ctrl = widget.controller;
    if (ctrl == null || ctrl.positions.length != 1) return;
    final pos = ctrl.position;
    final maxExtent = pos.maxScrollExtent;
    if (maxExtent <= 0 || trackHeight <= 0) return;

    final m = _metrics.value;
    final thumbHeight = _computeBaseThumbHeight(m, trackHeight);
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
    if (!_dragging && !_pressed) return;
    setState(() {
      _dragging = false;
      _pressed = false;
    });
    _scheduleHide();
  }

  double _computeBaseThumbHeight(_ScrollbarMetrics m, double trackHeight) {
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

          // Right-edge floating Liquid Glass capsule scrollbar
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

                  return Listener(
                    behavior: HitTestBehavior.translucent,
                    onPointerDown: _onPointerDown,
                    onPointerUp: (_) => _onPointerEnd(),
                    onPointerCancel: (_) => _onPointerEnd(),
                    child: GestureDetector(
                      behavior: HitTestBehavior.translucent,
                      onVerticalDragStart: _onDragStart,
                      onVerticalDragUpdate: (d) =>
                          _onDragUpdate(d, trackHeight),
                      onVerticalDragEnd: (_) => _onDragEnd(),
                      onVerticalDragCancel: _onDragEnd,
                      child: AnimatedOpacity(
                        opacity: _visible ? 1.0 : 0.0,
                        duration: _visible
                            ? const Duration(milliseconds: 240)
                            : const Duration(milliseconds: 360),
                        curve: _visible ? Curves.easeOut : Curves.easeIn,
                        child: AnimatedSlide(
                          offset: _visible
                              ? Offset.zero
                              : const Offset(0.32, 0.0),
                          duration: _visible
                              ? const Duration(milliseconds: 260)
                              : const Duration(milliseconds: 340),
                          curve: _visible
                              ? WindChimeMotion.jelly
                              : Curves.easeIn,
                          child: RepaintBoundary(
                            child: TweenAnimationBuilder<double>(
                              tween: Tween<double>(end: _active ? 1.0 : 0.0),
                              duration: const Duration(milliseconds: 260),
                              curve: Curves.easeOutCubic,
                              builder: (context, activeT, _) {
                                final double thumbW = lerpDouble(
                                  widget.thumbWidth,
                                  widget.thumbWidth + 3.0,
                                  activeT,
                                )!;
                                final Color idleTint = glass.isLightCover
                                    ? Colors.white.withValues(alpha: 0.24)
                                    : Colors.white.withValues(alpha: 0.12);
                                final Color activeTint = glass.accentColor
                                    .withValues(
                                      alpha: glass.isLightCover ? 0.38 : 0.32,
                                    );
                                final Color surfaceTint = Color.lerp(
                                  idleTint,
                                  activeTint,
                                  activeT,
                                )!;
                                final Color activeBorder =
                                    glass.buttonHighlightEnabled
                                    ? glass.accentColor.withValues(alpha: 0.85)
                                    : glass.glassBorderColor;
                                final Color borderColor = Color.lerp(
                                  glass.glassBorderColor,
                                  activeBorder,
                                  activeT,
                                )!;
                                final Color dropShadow = Color.lerp(
                                  Colors.black.withValues(
                                    alpha: glass.isLightCover ? 0.14 : 0.24,
                                  ),
                                  glass.accentColor.withValues(alpha: 0.34),
                                  activeT,
                                )!;

                                return ValueListenableBuilder<
                                  _ScrollbarMetrics
                                >(
                                  valueListenable: _metrics,
                                  builder: (context, m, _) {
                                    if (!_hasValidMetrics && !m.canScroll) {
                                      return const SizedBox.shrink();
                                    }
                                    final baseH = _computeBaseThumbHeight(
                                      m,
                                      trackHeight,
                                    );
                                    // Soft rubber-band compression at overscroll boundaries
                                    final compress =
                                        1.0 -
                                        (m.overscroll / 180.0).clamp(0.0, 0.36);
                                    final thumbH = (baseH * compress).clamp(
                                      26.0,
                                      baseH,
                                    );
                                    final travel = math.max(
                                      0.0,
                                      trackHeight - thumbH,
                                    );
                                    final thumbTop = m.fraction * travel;

                                    return Stack(
                                      clipBehavior: Clip.none,
                                      children: [
                                        // Subtle recessed glass rail fading in smoothly while dragging
                                        Positioned(
                                          top: 0,
                                          bottom: 0,
                                          right:
                                              widget.rightInset +
                                              (widget.thumbWidth - 3.5) * 0.5,
                                          width: 3.5,
                                          child: IgnorePointer(
                                            child: AnimatedOpacity(
                                              opacity: _active ? 1.0 : 0.0,
                                              duration: const Duration(
                                                milliseconds: 240,
                                              ),
                                              curve: Curves.ease,
                                              child: WindChimeGlassContainer(
                                                material: WindChimeGlassMaterial
                                                    .recessed,
                                                borderRadius:
                                                    BorderRadius.circular(2),
                                                child: const SizedBox.expand(),
                                              ),
                                            ),
                                          ),
                                        ),

                                        // Authentic Liquid Glass Capsule Thumb (`WindChimeGlassContainer`)
                                        Positioned(
                                          top: thumbTop,
                                          right: widget.rightInset,
                                          child: AnimatedScale(
                                            scale: _visible
                                                ? (_active ? 1.04 : 1.0)
                                                : 0.84,
                                            duration: const Duration(
                                              milliseconds: 260,
                                            ),
                                            curve: WindChimeMotion.jelly,
                                            child: DecoratedBox(
                                              decoration: BoxDecoration(
                                                borderRadius:
                                                    BorderRadius.circular(
                                                      thumbW * 0.5,
                                                    ),
                                                boxShadow: [
                                                  BoxShadow(
                                                    color: dropShadow,
                                                    offset: const Offset(0, 2),
                                                    blurRadius:
                                                        lerpDouble(
                                                          8.0,
                                                          12.0,
                                                          activeT,
                                                        )!,
                                                    blurStyle: BlurStyle.outer,
                                                  ),
                                                  BoxShadow(
                                                    color: Colors.black
                                                        .withValues(
                                                          alpha: 0.08,
                                                        ),
                                                    offset: const Offset(0, 1),
                                                    blurRadius: 4,
                                                    blurStyle: BlurStyle.outer,
                                                  ),
                                                ],
                                              ),
                                              child: WindChimeGlassContainer(
                                                material: WindChimeGlassMaterial
                                                    .standard,
                                                forceBackdropBlur:
                                                    _backdropMounted,
                                                backdropSigma: 8.0,
                                                width: thumbW,
                                                height: thumbH,
                                                borderRadius:
                                                    BorderRadius.circular(
                                                      thumbW * 0.5,
                                                    ),
                                                surfaceTint: surfaceTint,
                                                accentBorderColor: borderColor,
                                                child: const SizedBox.expand(),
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
