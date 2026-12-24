import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:windchime/ui/fluid_ui/theme/windchime_glass_theme.dart';
import 'package:windchime/ui/fluid_ui/theme/windchime_motion.dart';
import 'package:windchime/ui/fluid_ui/widgets/glass_container.dart';

/// 0ms-latency tactile press-scaled Liquid Glass button / container replicating original
/// `glass_ui` `touchstart`/`touchend` feel:
///
/// - Uses raw `Listener` instead of `GestureDetector.onTapDown` to eliminate Flutter's
///   100ms `kPressTimeout` delay inside scrollables/PageView.
/// - Smoothly tweens foreground highlight color over `300ms ease` (`.svg_color` / `.font_color`).
/// - Strictly shrink-wraps (`widthFactor: 1.0, heightFactor: 1.0`) so explicit `width`/`height`
///   buttons NEVER bleed hit-testing into empty space, with optional exact `circularHitTest`.
/// - When `width == null`, truly hugs content (`fit-content`) instead of stretching to `maxWidth`.
/// - Isolates inner glass content in `RepaintBoundary` so 120fps press scaling is pure GPU transform.
class WindChimeTactileButton extends StatefulWidget {
  const WindChimeTactileButton({
    super.key,
    required this.onTap,
    required this.builder,
    this.onLongPress,
    this.pressedScale = WindChimeMotion.scaleButtonPress,
    this.minTouchSize = 48.0,
    this.isActive = false,
    this.useGlassContainer = false,
    this.material = WindChimeGlassMaterial.standard,
    this.borderRadius = const BorderRadius.all(Radius.circular(25)),
    this.padding,
    this.width,
    this.height,
    this.forceBackdropBlur = false,
    this.circularHitTest = false,
    this.semanticLabel,
  });

  final VoidCallback? onTap;
  final VoidCallback? onLongPress;
  final Widget Function(
    BuildContext context,
    Color activeForegroundColor,
    bool isPressed,
  ) builder;
  final double pressedScale;
  final double minTouchSize;
  final bool isActive;
  final bool useGlassContainer;
  final WindChimeGlassMaterial material;
  final BorderRadius borderRadius;
  final EdgeInsetsGeometry? padding;
  final double? width;
  final double? height;
  final bool forceBackdropBlur;
  final bool circularHitTest;
  final String? semanticLabel;

  @override
  State<WindChimeTactileButton> createState() => _WindChimeTactileButtonState();
}

class _WindChimeTactileButtonState extends State<WindChimeTactileButton> {
  final GlobalKey _hitBoxKey = GlobalKey();
  bool _pressed = false;
  int? _activePointer;
  Offset? _downGlobalPos;
  double? _downScrollPixels;
  bool _longPressFired = false;
  Timer? _longPressTimer;

  @override
  void dispose() {
    _longPressTimer?.cancel();
    super.dispose();
  }

  void _setPressed(bool next) {
    if (_pressed == next || !mounted) return;
    setState(() => _pressed = next);
  }

  bool _isInsideShape(Offset localPosition) {
    final box = _hitBoxKey.currentContext?.findRenderObject() as RenderBox?;
    if (box == null || !box.hasSize) return true;
    final size = box.size;
    if (localPosition.dx < 0 ||
        localPosition.dy < 0 ||
        localPosition.dx > size.width ||
        localPosition.dy > size.height) {
      return false;
    }
    if (!widget.circularHitTest) return true;
    final cx = size.width * 0.5;
    final cy = size.height * 0.5;
    final r = (size.shortestSide * 0.5);
    final dx = localPosition.dx - cx;
    final dy = localPosition.dy - cy;
    return (dx * dx + dy * dy) <= (r * r);
  }

  void _handlePointerDown(PointerDownEvent event) {
    if (widget.onTap == null && widget.onLongPress == null) return;
    if (_activePointer != null) return;
    if (!_isInsideShape(event.localPosition)) return;
    // If inside an actively scrolling list (e.g., braking a fling), do NOT fire a tap on release!
    final scrollPos = Scrollable.maybeOf(context)?.position;
    if (scrollPos != null && scrollPos.isScrollingNotifier.value) {
      return;
    }

    _activePointer = event.pointer;
    _downGlobalPos = event.position;
    _downScrollPixels = scrollPos?.hasPixels == true ? scrollPos!.pixels : null;
    _longPressFired = false;
    _setPressed(true);

    _longPressTimer?.cancel();
    if (widget.onLongPress != null) {
      _longPressTimer = Timer(const Duration(milliseconds: 500), () {
        if (!mounted || _activePointer != event.pointer) return;
        _longPressFired = true;
        _setPressed(false);
        widget.onLongPress?.call();
      });
    }
  }

  void _handlePointerMove(PointerMoveEvent event) {
    if (_activePointer != event.pointer || _downGlobalPos == null) return;
    if ((event.position - _downGlobalPos!).distance > 10.0) {
      _cancelPointer();
      return;
    }
    final scrollPos = Scrollable.maybeOf(context)?.position;
    if (_downScrollPixels != null &&
        scrollPos != null &&
        scrollPos.hasPixels &&
        (scrollPos.pixels - _downScrollPixels!).abs() > 2.0) {
      _cancelPointer();
    }
  }

  void _handlePointerUp(PointerUpEvent event) {
    if (_activePointer != event.pointer) return;
    final scrollPos = Scrollable.maybeOf(context)?.position;
    final bool scrolled =
        _downScrollPixels != null &&
        scrollPos != null &&
        scrollPos.hasPixels &&
        (scrollPos.pixels - _downScrollPixels!).abs() > 2.0;
    final bool shouldTap =
        !_longPressFired && !scrolled && _isInsideShape(event.localPosition);
    _cancelPointer();
    if (shouldTap) {
      widget.onTap?.call();
    }
  }

  void _handlePointerCancel(PointerCancelEvent event) {
    if (_activePointer != event.pointer) return;
    _cancelPointer();
  }

  void _cancelPointer() {
    _longPressTimer?.cancel();
    _longPressTimer = null;
    _activePointer = null;
    _downGlobalPos = null;
    _downScrollPixels = null;
    _setPressed(false);
  }

  @override
  Widget build(BuildContext context) {
    final glass = WindChimeGlassTheme.of(context);
    final bool highlightOnPress = _pressed && glass.buttonHighlightEnabled;
    final Color targetFg = (widget.isActive || highlightOnPress)
        ? glass.accentColor
        : glass.foregroundStrongColor;

    final bool expandWidth = widget.width == double.infinity;
    final bool expandHeight = widget.height == double.infinity;

    final Widget visual = TweenAnimationBuilder<Color?>(
      tween: ColorTween(end: targetFg),
      duration: WindChimeMotion.standard,
      curve: Curves.ease,
      builder: (context, animatedFg, _) {
        final fg = animatedFg ?? targetFg;
        Widget content = widget.builder(context, fg, _pressed);
        if (widget.useGlassContainer) {
          // When `width == null`, avoid passing `Alignment.center` directly to Container
          // (which expands to maxWidth); instead let child hug its natural `fit-content` width!
          // When `width == double.infinity` or explicit finite width, center inside full box!
          if (widget.width == null && widget.height != null) {
            content = Align(
              alignment: Alignment.center,
              widthFactor: 1.0,
              child: content,
            );
          }
          content = WindChimeGlassContainer(
            material: widget.material,
            borderRadius: widget.borderRadius,
            padding: widget.padding,
            width: widget.width,
            height: widget.height,
            alignment: widget.width != null ? Alignment.center : null,
            forceBackdropBlur: widget.forceBackdropBlur,
            child: content,
          );
        } else if (widget.width != null ||
            widget.height != null ||
            widget.padding != null) {
          content = Container(
            width: widget.width,
            height: widget.height,
            padding: widget.padding,
            alignment: widget.width != null ? Alignment.center : null,
            child: content,
          );
        }
        return content;
      },
    );

    final double minW = expandWidth
        ? 0.0
        : (widget.circularHitTest
              ? (widget.width ?? widget.minTouchSize)
              : widget.minTouchSize);
    final double minH = expandHeight
        ? 0.0
        : (widget.circularHitTest
              ? (widget.height ?? widget.minTouchSize)
              : widget.minTouchSize);

    final Widget scaledVisual = AnimatedScale(
      scale: _pressed ? widget.pressedScale : 1.0,
      duration: _pressed
          ? const Duration(milliseconds: 110)
          : WindChimeMotion.standard,
      curve: _pressed ? Curves.easeOutCubic : WindChimeMotion.jelly,
      child: RepaintBoundary(child: visual),
    );

    final Widget interactive = Listener(
      behavior: widget.circularHitTest
          ? HitTestBehavior.translucent
          : HitTestBehavior.opaque,
      onPointerDown: _handlePointerDown,
      onPointerMove: _handlePointerMove,
      onPointerUp: _handlePointerUp,
      onPointerCancel: _handlePointerCancel,
      child: ConstrainedBox(
        key: _hitBoxKey,
        constraints: BoxConstraints(minWidth: minW, minHeight: minH),
        child: (expandWidth || expandHeight)
            ? SizedBox(
                width: expandWidth ? double.infinity : null,
                height: expandHeight ? double.infinity : null,
                child: scaledVisual,
              )
            : Center(
                widthFactor: 1.0,
                heightFactor: 1.0,
                child: scaledVisual,
              ),
      ),
    );

    if (widget.semanticLabel != null) {
      return Semantics(
        container: true,
        button: true,
        label: widget.semanticLabel,
        onTap: widget.onTap,
        child: interactive,
      );
    }
    return interactive;
  }
}
