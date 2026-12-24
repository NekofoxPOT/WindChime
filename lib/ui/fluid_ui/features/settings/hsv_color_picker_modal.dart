import 'dart:async';
import 'dart:ui';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:windchime/core/state/navigation_state.dart';
import 'package:windchime/core/state/windchime_state.dart';
import 'package:windchime/ui/fluid_ui/theme/windchime_glass_theme.dart';
import 'package:windchime/core/l10n/windchime_l10n.dart';
import 'package:windchime/ui/fluid_ui/theme/windchime_motion.dart';
import 'package:windchime/ui/fluid_ui/widgets/glass_container.dart';
import 'package:windchime/ui/fluid_ui/widgets/tactile_glass_button.dart';

/// Pure Native Flutter HSV Color Picker with Cover Dominant Color Swatches
/// (`doc/03 §4` — touch, stylus, and mouse compatible; stages until confirmed).
class WindChimeColorPickerModal extends ConsumerStatefulWidget {
  const WindChimeColorPickerModal({super.key});

  @override
  ConsumerState<WindChimeColorPickerModal> createState() =>
      _WindChimeColorPickerModalState();
}

class _WindChimeColorPickerModalState
    extends ConsumerState<WindChimeColorPickerModal> {
  late HSVColor _stagedHsv;
  late TextEditingController _hexController;

  @override
  void initState() {
    super.initState();
    final current = ref.read(uiPrefsProvider).accentColor;
    _stagedHsv = HSVColor.fromColor(current);
    _hexController = TextEditingController(text: _formatHex(current));
  }

  @override
  void dispose() {
    _hexController.dispose();
    super.dispose();
  }

  String _formatHex(Color c) {
    return '#${c.toARGB32().toRadixString(16).padLeft(8, '0').substring(2).toUpperCase()}';
  }

  void _setHsv(HSVColor next) {
    setState(() {
      _stagedHsv = next;
      _hexController.text = _formatHex(next.toColor());
    });
  }

  void _setFromColor(Color color) {
    _setHsv(HSVColor.fromColor(color));
  }

  void _onHexSubmitted(String raw) {
    final clean = raw.trim().replaceFirst('#', '');
    if (clean.length == 6) {
      final parsed = int.tryParse('FF$clean', radix: 16);
      if (parsed != null) {
        _setFromColor(Color(parsed));
      }
    }
  }

  Future<void> _commit() async {
    await ref
        .read(uiPrefsProvider.notifier)
        .setAccentColor(_stagedHsv.toColor());
    if (!mounted) return;
    ref.read(shellNavigationProvider.notifier).closeModal();
  }

  @override
  Widget build(BuildContext context) {
    final glass = WindChimeGlassTheme.of(context);
    final l10n = ref.watch(windChimeL10nProvider);
    final coverSwatches = ref.watch(
      playbackProvider.select((s) => s.dominantColors),
    );
    final stagedColor = _stagedHsv.toColor();
    final huePureColor = HSVColor.fromAHSV(1.0, _stagedHsv.hue, 1.0, 1.0).toColor();

    final recommended = <Color>[
      kWindChimeSakuraPink,
      ...coverSwatches,
      const Color(0xFF9AD0F5),
      const Color(0xFFB8E2C8),
      const Color(0xFFF6D49B),
    ].take(6).toList(growable: false);

    return Positioned.fill(
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => ref.read(shellNavigationProvider.notifier).closeModal(),
        child: TweenAnimationBuilder<double>(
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
            padding: const EdgeInsets.symmetric(horizontal: 20),
            child: GestureDetector(
              onTap: () {},
              child: TweenAnimationBuilder<double>(
                tween: Tween<double>(begin: 0.85, end: 1.0),
                duration: WindChimeMotion.standard,
                curve: WindChimeMotion.jelly,
                builder: (_, scale, child) =>
                    Transform.scale(scale: scale, child: child),
                child: WindChimeGlassContainer(
                  width: 320,
                  borderRadius: BorderRadius.circular(25),
                  padding: const EdgeInsets.all(18),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Row(
                        children: [
                          Text(
                            l10n.colorPickerTitle,
                            style: TextStyle(
                              fontSize: 16,
                              fontWeight: FontWeight.w700,
                              color: glass.foregroundStrongColor,
                            ),
                          ),
                          const Spacer(),
                          WindChimeTactileButton(
                            useGlassContainer: true,
                            height: 30,
                            minTouchSize: 34,
                            padding: const EdgeInsets.symmetric(horizontal: 10),
                            borderRadius: BorderRadius.circular(15),
                            onTap: () => _setFromColor(kWindChimeSakuraPink),
                            builder: (_, fg, _) => Text(
                              l10n.resetDefaultColor,
                              style: TextStyle(
                                fontSize: 11.5,
                                fontWeight: FontWeight.w600,
                                color: fg,
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Container(
                            width: 26,
                            height: 26,
                            decoration: BoxDecoration(
                              color: stagedColor,
                              shape: BoxShape.circle,
                              border: Border.all(
                                color: Colors.white.withValues(alpha: 0.7),
                                width: 1.5,
                              ),
                            ),
                          ),
                        ],
                      ),
                    const SizedBox(height: 14),

                    // 2D Saturation / Value Pad
                    LayoutBuilder(
                      builder: (context, constraints) {
                        const padHeight = 160.0;
                        final padWidth = constraints.maxWidth;
                        void updateSv(Offset local) {
                          final s = (local.dx / padWidth).clamp(0.0, 1.0);
                          final v = (1.0 - local.dy / padHeight).clamp(0.0, 1.0);
                          _setHsv(_stagedHsv.withSaturation(s).withValue(v));
                        }

                        return GestureDetector(
                          onPanDown: (d) => updateSv(d.localPosition),
                          onPanUpdate: (d) => updateSv(d.localPosition),
                          child: ClipRRect(
                            borderRadius: BorderRadius.circular(16),
                            child: SizedBox(
                              width: padWidth,
                              height: padHeight,
                              child: Stack(
                                fit: StackFit.expand,
                                children: [
                                  DecoratedBox(
                                    decoration: BoxDecoration(
                                      gradient: LinearGradient(
                                        colors: [Colors.white, huePureColor],
                                      ),
                                    ),
                                  ),
                                  const DecoratedBox(
                                    decoration: BoxDecoration(
                                      gradient: LinearGradient(
                                        begin: Alignment.topCenter,
                                        end: Alignment.bottomCenter,
                                        colors: [
                                          Colors.transparent,
                                          Colors.black,
                                        ],
                                      ),
                                    ),
                                  ),
                                  Positioned(
                                    left: (_stagedHsv.saturation * padWidth) - 9,
                                    top: ((1.0 - _stagedHsv.value) * padHeight) - 9,
                                    child: Container(
                                      width: 18,
                                      height: 18,
                                      decoration: BoxDecoration(
                                        color: stagedColor,
                                        shape: BoxShape.circle,
                                        border: Border.all(
                                          color: Colors.white,
                                          width: 2.2,
                                        ),
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        );
                      },
                    ),
                    const SizedBox(height: 12),

                    // Full-Spectrum Hue Slider
                    LayoutBuilder(
                      builder: (context, constraints) {
                        final barW = constraints.maxWidth;
                        void updateHue(Offset local) {
                          final h = ((local.dx / barW).clamp(0.0, 1.0)) * 360.0;
                          _setHsv(_stagedHsv.withHue(h % 360.0));
                        }

                        return GestureDetector(
                          onPanDown: (d) => updateHue(d.localPosition),
                          onPanUpdate: (d) => updateHue(d.localPosition),
                          child: SizedBox(
                            height: 24,
                            child: Stack(
                              alignment: Alignment.centerLeft,
                              children: [
                                Container(
                                  height: 16,
                                  decoration: BoxDecoration(
                                    borderRadius: BorderRadius.circular(8),
                                    gradient: const LinearGradient(
                                      colors: [
                                        Color(0xFFFF0000),
                                        Color(0xFFFFFF00),
                                        Color(0xFF00FF00),
                                        Color(0xFF00FFFF),
                                        Color(0xFF0000FF),
                                        Color(0xFFFF00FF),
                                        Color(0xFFFF0000),
                                      ],
                                    ),
                                  ),
                                ),
                                Positioned(
                                  left:
                                      ((_stagedHsv.hue / 360.0) * (barW - 18))
                                          .clamp(0.0, barW - 18),
                                  child: Container(
                                    width: 18,
                                    height: 18,
                                    decoration: BoxDecoration(
                                      color: huePureColor,
                                      shape: BoxShape.circle,
                                      border: Border.all(
                                        color: Colors.white,
                                        width: 2.2,
                                      ),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        );
                      },
                    ),
                    const SizedBox(height: 12),

                    // HEX Input Row
                    WindChimeGlassContainer(
                      height: 38,
                      borderRadius: BorderRadius.circular(14),
                      padding: const EdgeInsets.symmetric(horizontal: 12),
                      child: Row(
                        children: [
                          Text(
                            'HEX',
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w700,
                              color: glass.foregroundMutedColor,
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: TextField(
                              controller: _hexController,
                              style: TextStyle(
                                fontSize: 13.5,
                                fontWeight: FontWeight.w700,
                                color: glass.foregroundStrongColor,
                                fontFeatures: const [
                                  FontFeature.tabularFigures(),
                                ],
                              ),
                              decoration: const InputDecoration(
                                isDense: true,
                                border: InputBorder.none,
                              ),
                              onSubmitted: _onHexSubmitted,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 12),

                    // Cover Dominant Recommended Swatches + Sakura Pink (doc/03 §4)
                    Align(
                      alignment: Alignment.centerLeft,
                      child: Text(
                        coverSwatches.isNotEmpty
                            ? l10n.coverSwatchesTitle
                            : l10n.defaultSwatchesTitle,
                        style: TextStyle(
                          fontSize: 11.5,
                          color: glass.foregroundMutedColor,
                        ),
                      ),
                    ),
                    const SizedBox(height: 8),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        for (final c in recommended)
                          GestureDetector(
                            onTap: () => _setFromColor(c),
                            child: Container(
                              width: 34,
                              height: 34,
                              decoration: BoxDecoration(
                                color: c,
                                shape: BoxShape.circle,
                                border: Border.all(
                                  color: c.toARGB32() == stagedColor.toARGB32()
                                      ? Colors.white
                                      : Colors.white.withValues(alpha: 0.35),
                                  width: c.toARGB32() == stagedColor.toARGB32()
                                      ? 2.5
                                      : 1.2,
                                ),
                              ),
                            ),
                          ),
                      ],
                    ),
                    const SizedBox(height: 16),
                    Row(
                      children: [
                        Expanded(
                          child: WindChimeTactileButton(
                            useGlassContainer: true,
                            width: double.infinity,
                            height: 44,
                            padding: const EdgeInsets.symmetric(horizontal: 14),
                            borderRadius: BorderRadius.circular(22),
                            onTap: () => ref
                                .read(shellNavigationProvider.notifier)
                                .closeModal(),
                            builder: (_, fg, _) => Text(
                              l10n.cancel,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 14,
                                fontWeight: FontWeight.w600,
                                color: fg,
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: WindChimeTactileButton(
                            useGlassContainer: true,
                            width: double.infinity,
                            height: 44,
                            padding: const EdgeInsets.symmetric(horizontal: 14),
                            borderRadius: BorderRadius.circular(22),
                            isActive: true,
                            onTap: () => unawaited(_commit()),
                            builder: (_, fg, _) => Text(
                              l10n.applyAccentColor,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 14,
                                fontWeight: FontWeight.w700,
                                color: fg,
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
