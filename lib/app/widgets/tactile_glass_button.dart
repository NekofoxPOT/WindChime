import 'package:material_ui/material_ui.dart';
import 'package:windchime/app/theme/windchime_glass_theme.dart';
import 'package:windchime/app/theme/windchime_motion.dart';
import 'package:windchime/app/widgets/glass_container.dart';

/// Tactile press-scaled Liquid Glass button / container honoring WindChime's 3-tier scale
/// hierarchy (`0.95` container / `0.90` button / `0.85` icon) and optional instant accent glow.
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
    this.semanticLabel,
  });

  final VoidCallback? onTap;
  final VoidCallback? onLongPress;
  final Widget Function(BuildContext context, Color activeForegroundColor, bool isPressed)
      builder;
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
  final String? semanticLabel;

  @override
  State<WindChimeTactileButton> createState() => _WindChimeTactileButtonState();
}

class _WindChimeTactileButtonState extends State<WindChimeTactileButton> {
  bool _pressed = false;

  void _setPressed(bool next) {
    if (_pressed == next) return;
    setState(() => _pressed = next);
  }

  @override
  Widget build(BuildContext context) {
    final glass = WindChimeGlassTheme.of(context);
    final bool highlightOnPress = _pressed && glass.buttonHighlightEnabled;
    final Color fg = (widget.isActive || highlightOnPress)
        ? glass.readableAccentColor
        : glass.foregroundStrongColor;

    Widget content = widget.builder(context, fg, _pressed);
    if (widget.useGlassContainer) {
      content = WindChimeGlassContainer(
        material: widget.material,
        borderRadius: widget.borderRadius,
        padding: widget.padding,
        width: widget.width,
        height: widget.height,
        alignment: Alignment.center,
        forceBackdropBlur: widget.forceBackdropBlur,
        accentBorderColor: widget.isActive
            ? glass.readableAccentColor.withValues(alpha: 0.65)
            : null,
        surfaceTint: widget.isActive
            ? glass.accentColor.withValues(
                alpha: glass.isLightCover ? 0.24 : 0.16,
              )
            : null,
        child: content,
      );
    } else if (widget.width != null ||
        widget.height != null ||
        widget.padding != null) {
      content = Container(
        width: widget.width,
        height: widget.height,
        padding: widget.padding,
        alignment: Alignment.center,
        child: content,
      );
    }

    final Widget interactive = GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTapDown: widget.onTap == null && widget.onLongPress == null
          ? null
          : (_) => _setPressed(true),
      onTapUp: (_) => _setPressed(false),
      onTapCancel: () => _setPressed(false),
      onTap: widget.onTap,
      onLongPress: widget.onLongPress,
      child: ConstrainedBox(
        constraints: BoxConstraints(
          minWidth: widget.minTouchSize,
          minHeight: widget.minTouchSize,
        ),
        child: Center(
          widthFactor: widget.width == null ? 1.0 : null,
          heightFactor: widget.height == null ? 1.0 : null,
          child: AnimatedScale(
            scale: _pressed ? widget.pressedScale : 1.0,
            duration: WindChimeMotion.fast,
            curve: WindChimeMotion.snappyPress,
            child: content,
          ),
        ),
      ),
    );

    if (widget.semanticLabel != null) {
      return Semantics(
        container: true,
        button: true,
        label: widget.semanticLabel,
        child: interactive,
      );
    }
    return interactive;
  }
}
