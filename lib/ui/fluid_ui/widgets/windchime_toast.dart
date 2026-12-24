import 'package:material_ui/material_ui.dart';
import 'package:windchime/ui/fluid_ui/theme/windchime_motion.dart';
import 'package:windchime/ui/fluid_ui/widgets/glass_container.dart';

/// Floating Liquid Glass Toast capsule with high-readability frosted backing (D13)
/// and automatic `BackdropFilter` unmount once faded out so idle frames pay zero GPU cost.
class WindChimeToastOverlay extends StatefulWidget {
  const WindChimeToastOverlay({
    super.key,
    required this.message,
    required this.visible,
  });

  final String? message;
  final bool visible;

  @override
  State<WindChimeToastOverlay> createState() => _WindChimeToastOverlayState();
}

class _WindChimeToastOverlayState extends State<WindChimeToastOverlay>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  String? _renderedMessage;

  @override
  void initState() {
    super.initState();
    _renderedMessage = widget.message;
    _controller = AnimationController(
      vsync: this,
      duration: WindChimeMotion.medium,
      reverseDuration: const Duration(milliseconds: 220),
      value: (widget.visible && widget.message != null) ? 1.0 : 0.0,
    )..addStatusListener((status) {
        if (status == AnimationStatus.dismissed && mounted) {
          setState(() {});
        }
      });
  }

  @override
  void didUpdateWidget(covariant WindChimeToastOverlay oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.message != null) {
      _renderedMessage = widget.message;
    }
    final show = widget.visible && widget.message != null;
    if (show) {
      _controller.forward();
    } else {
      _controller.reverse();
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _controller,
      builder: (context, _) {
        if (_controller.isDismissed || _renderedMessage == null) {
          return const SizedBox.shrink();
        }
        final topInset = MediaQuery.paddingOf(context).top;
        final slideT = WindChimeMotion.jelly.transform(_controller.value);
        final opacityT = Curves.ease.transform(_controller.value).clamp(0.0, 1.0);
        // Fixed high-contrast white frosted card with dark text regardless of cover brightness
        const Color fixedSurface = Color.fromRGBO(255, 255, 255, 0.92);
        const Color fixedTextColor = Color(0xFF1C1C1E);

        return Positioned(
          top: topInset + 18,
          left: 24,
          right: 24,
          child: IgnorePointer(
            child: Center(
              child: Transform.translate(
                offset: Offset(0, (1.0 - slideT) * -28.0),
                child: Opacity(
                  opacity: opacityT,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(22),
                      boxShadow: const [
                        BoxShadow(
                          color: Color.fromRGBO(0, 0, 0, 0.14),
                          blurRadius: 16,
                          offset: Offset(0, 6),
                        ),
                      ],
                    ),
                    child: WindChimeGlassContainer(
                      forceBackdropBlur: true,
                      backdropSigma: 12,
                      surfaceTint: fixedSurface,
                      borderRadius: BorderRadius.circular(22),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 20,
                        vertical: 11,
                      ),
                      child: Text(
                        _renderedMessage!,
                        maxLines: 2,
                        textAlign: TextAlign.center,
                        style: const TextStyle(
                          fontSize: 13.5,
                          fontWeight: FontWeight.w600,
                          color: fixedTextColor,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}
