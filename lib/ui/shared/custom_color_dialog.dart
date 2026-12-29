import 'package:material_ui/material_ui.dart';
import 'package:windchime/core/l10n/windchime_l10n.dart';
import 'package:windchime/core/platform/windchime_haptics.dart';
import 'package:windchime/ui/fluid_ui/theme/windchime_glass_theme.dart';

/// Shared zero-blur Material 3 HSV custom accent color picker dialog used by
/// `native_ui` (简约) and `agile_ui` (灵动).
Future<void> showWindChimeCustomColorDialog({
  required BuildContext context,
  required Color initialColor,
  required List<Color> coverSwatches,
  required WindChimeL10n l10n,
  required ValueChanged<Color> onSelected,
}) {
  return showDialog<void>(
    context: context,
    builder: (_) => _WindChimeCustomColorDialog(
      initialColor: initialColor,
      coverSwatches: coverSwatches,
      l10n: l10n,
      onSelected: onSelected,
    ),
  );
}

class _WindChimeCustomColorDialog extends StatefulWidget {
  const _WindChimeCustomColorDialog({
    required this.initialColor,
    required this.coverSwatches,
    required this.l10n,
    required this.onSelected,
  });

  final Color initialColor;
  final List<Color> coverSwatches;
  final WindChimeL10n l10n;
  final ValueChanged<Color> onSelected;

  @override
  State<_WindChimeCustomColorDialog> createState() =>
      _WindChimeCustomColorDialogState();
}

class _WindChimeCustomColorDialogState
    extends State<_WindChimeCustomColorDialog> {
  late HSVColor _hsv;
  late TextEditingController _hexCtrl;

  @override
  void initState() {
    super.initState();
    _hsv = HSVColor.fromColor(widget.initialColor);
    _hexCtrl = TextEditingController(text: _formatHex(widget.initialColor));
  }

  @override
  void dispose() {
    _hexCtrl.dispose();
    super.dispose();
  }

  String _formatHex(Color c) {
    return '#${c.toARGB32().toRadixString(16).padLeft(8, '0').substring(2).toUpperCase()}';
  }

  void _updateHsv(HSVColor next) {
    setState(() {
      _hsv = next;
      _hexCtrl.text = _formatHex(next.toColor());
    });
  }

  void _applyHex(String raw) {
    final clean = raw.trim().replaceFirst('#', '');
    if (clean.length == 6) {
      final parsed = int.tryParse('FF$clean', radix: 16);
      if (parsed != null) {
        _updateHsv(HSVColor.fromColor(Color(parsed)));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = widget.l10n;
    final preview = _hsv.toColor();
    final huePure = HSVColor.fromAHSV(1.0, _hsv.hue, 1.0, 1.0).toColor();
    final onPreview = preview.computeLuminance() > 0.45
        ? Colors.black
        : Colors.white;

    final swatches = <Color>[
      kWindChimeSakuraPink,
      ...widget.coverSwatches,
      const Color(0xFF90CAF9),
      const Color(0xFFA5D6A7),
      const Color(0xFFFFCC80),
    ].take(6).toList(growable: false);

    return AlertDialog(
      title: Text(l10n.colorPickerTitle),
      content: SingleChildScrollView(
        child: SizedBox(
          width: 300,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // Live rounded color preview banner
              Container(
                height: 54,
                decoration: BoxDecoration(
                  color: preview,
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(
                    color: Colors.white.withValues(alpha: 0.16),
                  ),
                ),
                alignment: Alignment.center,
                child: Text(
                  _formatHex(preview),
                  style: TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                    color: onPreview,
                    letterSpacing: 1.0,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ),
              const SizedBox(height: 12),

              // Hex input
              TextField(
                controller: _hexCtrl,
                decoration: const InputDecoration(
                  isDense: true,
                  labelText: 'HEX',
                  hintText: '#F4C6CE',
                  border: OutlineInputBorder(),
                ),
                onSubmitted: _applyHex,
                onChanged: (v) {
                  if (v.trim().replaceFirst('#', '').length == 6) {
                    _applyHex(v);
                  }
                },
              ),
              const SizedBox(height: 14),

              // Hue slider with rainbow track
              _GradientHsvSlider(
                label: 'H',
                valueText: '${_hsv.hue.round()}°',
                value: _hsv.hue / 360.0,
                colors: const [
                  Color(0xFFFF0000),
                  Color(0xFFFFFF00),
                  Color(0xFF00FF00),
                  Color(0xFF00FFFF),
                  Color(0xFF0000FF),
                  Color(0xFFFF00FF),
                  Color(0xFFFF0000),
                ],
                onChanged: (v) =>
                    _updateHsv(_hsv.withHue((v * 360.0).clamp(0.0, 360.0))),
              ),
              const SizedBox(height: 10),

              // Saturation slider
              _GradientHsvSlider(
                label: 'S',
                valueText: '${(_hsv.saturation * 100).round()}%',
                value: _hsv.saturation,
                colors: [Colors.white, huePure],
                onChanged: (v) => _updateHsv(_hsv.withSaturation(v)),
              ),
              const SizedBox(height: 10),

              // Value / Brightness slider
              _GradientHsvSlider(
                label: 'V',
                valueText: '${(_hsv.value * 100).round()}%',
                value: _hsv.value,
                colors: [
                  Colors.black,
                  HSVColor.fromAHSV(1.0, _hsv.hue, _hsv.saturation, 1.0)
                      .toColor(),
                ],
                onChanged: (v) => _updateHsv(_hsv.withValue(v)),
              ),
              const SizedBox(height: 14),

              // Quick swatches + Sakura Pink default reset
              Wrap(
                spacing: 8,
                runSpacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  for (final c in swatches)
                    GestureDetector(
                      onTap: () {
                        WindChimeHaptics.tap();
                        _updateHsv(HSVColor.fromColor(c));
                      },
                      child: Container(
                        width: 28,
                        height: 28,
                        decoration: BoxDecoration(
                          color: c,
                          shape: BoxShape.circle,
                          border: Border.all(
                            color: preview.toARGB32() == c.toARGB32()
                                ? Colors.white
                                : Colors.white.withValues(alpha: 0.22),
                            width: preview.toARGB32() == c.toARGB32()
                                ? 2.2
                                : 1.0,
                          ),
                        ),
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 8),
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(
                  style: TextButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    padding: const EdgeInsets.symmetric(horizontal: 6),
                  ),
                  onPressed: () {
                    WindChimeHaptics.tap();
                    _updateHsv(HSVColor.fromColor(kWindChimeSakuraPink));
                  },
                  icon: const Icon(Icons.restore_rounded, size: 16),
                  label: Text(l10n.resetSakuraBtn),
                ),
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(l10n.cancel),
        ),
        FilledButton(
          onPressed: () {
            WindChimeHaptics.tap();
            widget.onSelected(preview);
            Navigator.of(context).pop();
          },
          child: Text(l10n.applyColorBtn),
        ),
      ],
    );
  }
}

class _GradientHsvSlider extends StatelessWidget {
  const _GradientHsvSlider({
    required this.label,
    required this.valueText,
    required this.value,
    required this.colors,
    required this.onChanged,
  });

  final String label;
  final String valueText;
  final double value;
  final List<Color> colors;
  final ValueChanged<double> onChanged;

  @override
  Widget build(BuildContext context) {
    final v = value.clamp(0.0, 1.0);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(
              label,
              style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
            ),
            Text(
              valueText,
              style: const TextStyle(
                fontSize: 11.5,
                fontFeatures: [FontFeature.tabularFigures()],
              ),
            ),
          ],
        ),
        const SizedBox(height: 4),
        SizedBox(
          height: 26,
          child: LayoutBuilder(
            builder: (context, constraints) {
              final w = constraints.maxWidth;
              void handle(double dx) {
                if (w <= 0) return;
                onChanged((dx / w).clamp(0.0, 1.0));
              }

              return GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTapDown: (d) => handle(d.localPosition.dx),
                onHorizontalDragStart: (d) => handle(d.localPosition.dx),
                onHorizontalDragUpdate: (d) => handle(d.localPosition.dx),
                child: Stack(
                  alignment: Alignment.centerLeft,
                  clipBehavior: Clip.none,
                  children: [
                    Container(
                      height: 12,
                      width: w,
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(999),
                        gradient: LinearGradient(colors: colors),
                        border: Border.all(
                          color: Colors.white.withValues(alpha: 0.22),
                          width: 0.8,
                        ),
                      ),
                    ),
                    Positioned(
                      left: (v * w - 10.0).clamp(0.0, (w - 20.0).clamp(0.0, w)),
                      child: Container(
                        width: 20,
                        height: 20,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: Colors.white,
                          border: Border.all(
                            color: Colors.black.withValues(alpha: 0.35),
                            width: 1.5,
                          ),
                          boxShadow: const [
                            BoxShadow(
                              color: Color.fromRGBO(0, 0, 0, 0.35),
                              blurRadius: 4,
                              offset: Offset(0, 1),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              );
            },
          ),
        ),
      ],
    );
  }
}
