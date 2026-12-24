import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:windchime/core/platform/platform_bridge.dart';
import 'package:windchime/core/platform/windchime_haptics.dart';
import 'package:windchime/core/state/navigation_state.dart';
import 'package:windchime/core/state/windchime_state.dart';
import 'package:windchime/ui/fluid_ui/theme/windchime_glass_theme.dart';
import 'package:windchime/core/l10n/windchime_l10n.dart';
import 'package:windchime/ui/fluid_ui/theme/windchime_motion.dart';
import 'package:windchime/ui/fluid_ui/widgets/glass_container.dart';
import 'package:windchime/ui/fluid_ui/widgets/tactile_glass_button.dart';

/// Pure mathematical helper for 1:1 interactive avatar cropping.
///
/// Guarantees that the displayed image ALWAYS covers the entire `cropViewSize × cropViewSize`
/// square aperture (`scale >= 1.0`, offset clamped to `[-maxDx..maxDx, -maxDy..maxDy]`), and
/// computes the exact 1:1 pixel rectangle in the original staged source image.
class AvatarCropGeometry {
  const AvatarCropGeometry({
    required this.imageWidth,
    required this.imageHeight,
  });

  static const double minScale = 1.0;
  static const double maxScale = 5.0;

  final int imageWidth;
  final int imageHeight;

  double baseScale(double cropViewSize) {
    final minEdge = math.min(imageWidth, imageHeight).toDouble();
    if (minEdge <= 0 || cropViewSize <= 0) return 1.0;
    return cropViewSize / minEdge;
  }

  Size displayedSize(double cropViewSize, double scale) {
    final total = baseScale(cropViewSize) * scale.clamp(minScale, maxScale);
    return Size(imageWidth * total, imageHeight * total);
  }

  Offset clampOffset({
    required Offset offset,
    required double scale,
    required double cropViewSize,
  }) {
    final disp = displayedSize(cropViewSize, scale);
    final maxDx = math.max(0.0, (disp.width - cropViewSize) / 2.0);
    final maxDy = math.max(0.0, (disp.height - cropViewSize) / 2.0);
    return Offset(
      offset.dx.clamp(-maxDx, maxDx),
      offset.dy.clamp(-maxDy, maxDy),
    );
  }

  /// Applies pinch zoom + pan anchored around [focalRelativeToCenter] and clamps strictly.
  ({double scale, Offset offset}) applyScaleUpdate({
    required double oldScale,
    required Offset oldOffset,
    required double nextScale,
    required Offset focalRelativeToCenter,
    required Offset panDelta,
    required double cropViewSize,
  }) {
    final clampedScale = nextScale.clamp(minScale, maxScale);
    final safeOld = oldScale <= 0 ? 1.0 : oldScale;
    final prevFocal = focalRelativeToCenter - panDelta;
    final imgPoint = (prevFocal - oldOffset) / safeOld;
    final rawOffset = focalRelativeToCenter - imgPoint * clampedScale;
    final clampedOffset = clampOffset(
      offset: rawOffset,
      scale: clampedScale,
      cropViewSize: cropViewSize,
    );
    return (scale: clampedScale, offset: clampedOffset);
  }

  /// Converts the current viewport state back into an exact 1:1 pixel square on the source image.
  ({int left, int top, int side}) computePixelCropRect({
    required double scale,
    required Offset offset,
    required double cropViewSize,
  }) {
    final safeScale = scale.clamp(minScale, maxScale);
    final totalScale = baseScale(cropViewSize) * safeScale;
    final disp = Size(imageWidth * totalScale, imageHeight * totalScale);
    final clampedOffset = clampOffset(
      offset: offset,
      scale: safeScale,
      cropViewSize: cropViewSize,
    );

    final visLeft = (disp.width - cropViewSize) / 2.0 - clampedOffset.dx;
    final visTop = (disp.height - cropViewSize) / 2.0 - clampedOffset.dy;

    final maxSide = math.min(imageWidth, imageHeight).clamp(1, 1 << 20);
    final side = (cropViewSize / totalScale).round().clamp(1, maxSide);
    final int maxLeft = math.max(0, imageWidth - side);
    final int maxTop = math.max(0, imageHeight - side);
    final int left = (visLeft / totalScale).round().clamp(0, maxLeft);
    final int top = (visTop / totalScale).round().clamp(0, maxTop);
    return (left: left, top: top, side: side);
  }
}

/// Pure native Flutter 1:1 interactive Liquid Glass avatar cropper modal.
///
/// Supports 1-finger panning, 2-finger focal-point pinch zoom (`1.0× ~ 5.0×`), double-tap
/// zoom toggle (`1.0× ↔ 2.2×`), plus an ergonomic single-hand liquid-glass zoom slider.
class WindChimeAvatarCropModal extends ConsumerStatefulWidget {
  const WindChimeAvatarCropModal({super.key, required this.source});

  final AvatarSourceImage source;

  @override
  ConsumerState<WindChimeAvatarCropModal> createState() =>
      _WindChimeAvatarCropModalState();
}

class _WindChimeAvatarCropModalState
    extends ConsumerState<WindChimeAvatarCropModal> {
  double _scale = 1.0;
  Offset _offset = Offset.zero;
  double _gestureStartScale = 1.0;
  Offset _gestureLastFocal = Offset.zero;
  bool _interacting = false;
  bool _saving = false;
  bool _applied = false;
  double _cropViewSize = 300.0;

  AvatarCropGeometry get _geometry => AvatarCropGeometry(
    imageWidth: widget.source.width,
    imageHeight: widget.source.height,
  );

  bool get _isModified =>
      (_scale - 1.0).abs() > 0.01 || _offset.distance > 1.0;

  @override
  void dispose() {
    if (!_applied) {
      unawaited(
        WindChimePlatformBridge.instance.discardAvatarSource(
          widget.source.path,
        ),
      );
    }
    super.dispose();
  }

  void _resetTransform() {
    WindChimeHaptics.tap();
    setState(() {
      _scale = 1.0;
      _offset = Offset.zero;
    });
  }

  void _handleDoubleTap() {
    WindChimeHaptics.tap();
    setState(() {
      if (_scale > 1.25) {
        _scale = 1.0;
        _offset = Offset.zero;
      } else {
        _scale = 2.2;
        _offset = _geometry.clampOffset(
          offset: _offset * 2.2,
          scale: _scale,
          cropViewSize: _cropViewSize,
        );
      }
    });
  }

  void _setZoomFromSlider(double nextScale) {
    final clamped = nextScale.clamp(
      AvatarCropGeometry.minScale,
      AvatarCropGeometry.maxScale,
    );
    final res = _geometry.applyScaleUpdate(
      oldScale: _scale,
      oldOffset: _offset,
      nextScale: clamped,
      focalRelativeToCenter: Offset.zero,
      panDelta: Offset.zero,
      cropViewSize: _cropViewSize,
    );
    setState(() {
      _scale = res.scale;
      _offset = res.offset;
    });
  }

  Future<void> _confirmCrop() async {
    if (_saving) return;
    WindChimeHaptics.impact();
    setState(() => _saving = true);

    final rect = _geometry.computePixelCropRect(
      scale: _scale,
      offset: _offset,
      cropViewSize: _cropViewSize,
    );

    final savedPath = await WindChimePlatformBridge.instance.cropAndSaveAvatar(
      sourcePath: widget.source.path,
      cropLeft: rect.left,
      cropTop: rect.top,
      cropSide: rect.side,
    );

    if (!mounted) return;
    final l10n = ref.read(windChimeL10nProvider);
    if (savedPath == null || savedPath.isEmpty) {
      setState(() => _saving = false);
      ref.read(toastProvider.notifier).show(l10n.avatarCropFailedToast);
      return;
    }

    _applied = true;
    await ref.read(uiPrefsProvider.notifier).setSettingsAvatarPath(savedPath);
    if (!mounted) return;
    ref.read(toastProvider.notifier).show(l10n.avatarUpdatedToast);
    ref.read(shellNavigationProvider.notifier).closeModal();
  }

  void _cancelCrop() {
    if (_saving) return;
    WindChimeHaptics.tap();
    ref.read(shellNavigationProvider.notifier).closeModal();
  }

  @override
  Widget build(BuildContext context) {
    final glass = WindChimeGlassTheme.of(context);
    final l10n = ref.watch(windChimeL10nProvider);
    final media = MediaQuery.of(context);
    final double zoomSliderMax = AvatarCropGeometry.maxScale;
    final double zoomFraction = ((_scale - 1.0) / (zoomSliderMax - 1.0)).clamp(
      0.0,
      1.0,
    );

    return ColoredBox(
      color: const Color.fromRGBO(10, 12, 16, 0.90),
      child: SafeArea(
        child: Column(
          children: [
            // Top bar: Title + Reset transform button
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 12, 20, 8),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      l10n.avatarCropTitle,
                      style: const TextStyle(
                        fontSize: 17,
                        fontWeight: FontWeight.w700,
                        color: Colors.white,
                      ),
                    ),
                  ),
                  AnimatedOpacity(
                    opacity: _isModified ? 1.0 : 0.38,
                    duration: const Duration(milliseconds: 180),
                    child: WindChimeTactileButton(
                      useGlassContainer: true,
                      height: 34,
                      minTouchSize: 36,
                      padding: const EdgeInsets.symmetric(horizontal: 14),
                      borderRadius: BorderRadius.circular(17),
                      pressedScale: WindChimeMotion.scaleButtonPress,
                      onTap: _isModified ? _resetTransform : null,
                      builder: (_, _, _) => Text(
                        l10n.avatarCropReset,
                        style: const TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w700,
                          color: Colors.white,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),

            // Interactive 1:1 crop viewport
            Expanded(
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final vw = constraints.maxWidth;
                  final vh = constraints.maxHeight;
                  final cropSize = (math.min(vw - 44.0, vh - 44.0)).clamp(
                    200.0,
                    380.0,
                  );
                  _cropViewSize = cropSize;
                  final baseDisp = _geometry.displayedSize(cropSize, 1.0);
                  final clampedOffset = _geometry.clampOffset(
                    offset: _offset,
                    scale: _scale,
                    cropViewSize: cropSize,
                  );
                  final viewportCenter = Offset(vw / 2.0, vh / 2.0);

                  return ClipRect(
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onDoubleTap: _handleDoubleTap,
                      onScaleStart: (details) {
                        _gestureStartScale = _scale;
                        _gestureLastFocal = details.localFocalPoint;
                        setState(() => _interacting = true);
                      },
                      onScaleUpdate: (details) {
                        final panDelta =
                            details.localFocalPoint - _gestureLastFocal;
                        _gestureLastFocal = details.localFocalPoint;
                        final focalRel =
                            details.localFocalPoint - viewportCenter;
                        final res = _geometry.applyScaleUpdate(
                          oldScale: _scale,
                          oldOffset: _offset,
                          nextScale: _gestureStartScale * details.scale,
                          focalRelativeToCenter: focalRel,
                          panDelta: panDelta,
                          cropViewSize: cropSize,
                        );
                        setState(() {
                          _scale = res.scale;
                          _offset = res.offset;
                        });
                      },
                      onScaleEnd: (_) => setState(() => _interacting = false),
                      child: Stack(
                        fit: StackFit.expand,
                        children: [
                          // Unconstrained OverflowBox + uniform GPU scale ensures tall/wide
                          // images and high zoom (up to 5.0×) NEVER clamp to viewport bounds
                          // or distort aspect ratio!
                          OverflowBox(
                            alignment: Alignment.center,
                            minWidth: 0,
                            maxWidth: double.infinity,
                            minHeight: 0,
                            maxHeight: double.infinity,
                            child: Transform.translate(
                              offset: clampedOffset,
                              child: Transform.scale(
                                scale: _scale,
                                alignment: Alignment.center,
                                child: SizedBox(
                                  key: const ValueKey<String>(
                                    'avatar_crop_image_box',
                                  ),
                                  width: baseDisp.width,
                                  height: baseDisp.height,
                                  child: Image.file(
                                    File(widget.source.path),
                                    width: baseDisp.width,
                                    height: baseDisp.height,
                                    fit: BoxFit.contain,
                                    filterQuality: FilterQuality.medium,
                                    gaplessPlayback: true,
                                    errorBuilder: (_, _, _) => const SizedBox(),
                                  ),
                                ),
                              ),
                            ),
                          ),

                          // 1:1 Square + Inscribed Circle Mask & 3x3 Guide Overlay
                          IgnorePointer(
                            child: CustomPaint(
                              painter: _AvatarCropOverlayPainter(
                                cropSize: cropSize,
                                accentColor: glass.accentColor,
                                gridAlpha: _interacting ? 0.42 : 0.18,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  );
                },
              ),
            ),

            // Bottom Controls: Hint + Single-Hand Zoom Slider + Cancel / Apply Buttons
            Padding(
              padding: EdgeInsets.fromLTRB(
                22,
                10,
                22,
                math.max(18.0, media.padding.bottom > 0 ? 14.0 : 22.0),
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    l10n.avatarCropHint,
                    style: TextStyle(
                      fontSize: 12,
                      color: Colors.white.withValues(alpha: 0.72),
                    ),
                  ),
                  const SizedBox(height: 12),

                  // Ergonomic single-hand zoom bar (1.0× ~ 4.0×)
                  LayoutBuilder(
                    builder: (context, constraints) {
                      final barW = constraints.maxWidth;
                      void updateFromDx(double dx) {
                        final frac = (dx / barW).clamp(0.0, 1.0);
                        _setZoomFromSlider(1.0 + frac * (zoomSliderMax - 1.0));
                      }

                      return GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTapDown: (d) {
                          WindChimeHaptics.tick();
                          updateFromDx(d.localPosition.dx);
                        },
                        onHorizontalDragStart: (_) =>
                            setState(() => _interacting = true),
                        onHorizontalDragUpdate: (d) =>
                            updateFromDx(d.localPosition.dx),
                        onHorizontalDragEnd: (_) =>
                            setState(() => _interacting = false),
                        child: WindChimeGlassContainer(
                          height: 36,
                          borderRadius: BorderRadius.circular(18),
                          child: Stack(
                            fit: StackFit.expand,
                            children: [
                              FractionallySizedBox(
                                alignment: Alignment.centerLeft,
                                widthFactor: zoomFraction,
                                child: Container(
                                  decoration: BoxDecoration(
                                    color: glass.accentColor.withValues(
                                      alpha: 0.58,
                                    ),
                                    borderRadius: BorderRadius.circular(18),
                                  ),
                                ),
                              ),
                              Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 14,
                                ),
                                child: Row(
                                  mainAxisAlignment:
                                      MainAxisAlignment.spaceBetween,
                                  children: [
                                    const Text(
                                      '1.0×',
                                      style: TextStyle(
                                        fontSize: 11.5,
                                        fontWeight: FontWeight.w600,
                                        color: Colors.white70,
                                        fontFeatures: [
                                          FontFeature.tabularFigures(),
                                        ],
                                      ),
                                    ),
                                    Text(
                                      '${_scale.toStringAsFixed(1)}×',
                                      style: const TextStyle(
                                        fontSize: 12,
                                        fontWeight: FontWeight.w700,
                                        color: Colors.white,
                                        fontFeatures: [
                                          FontFeature.tabularFigures(),
                                        ],
                                      ),
                                    ),
                                    Text(
                                      '${zoomSliderMax.toStringAsFixed(1)}×',
                                      style: const TextStyle(
                                        fontSize: 11.5,
                                        fontWeight: FontWeight.w600,
                                        color: Colors.white70,
                                        fontFeatures: [
                                          FontFeature.tabularFigures(),
                                        ],
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                        ),
                      );
                    },
                  ),
                  const SizedBox(height: 16),

                  // Action Row: Cancel | Apply
                  Row(
                    children: [
                      Expanded(
                        child: WindChimeTactileButton(
                          useGlassContainer: true,
                          height: 46,
                          borderRadius: BorderRadius.circular(23),
                          pressedScale: WindChimeMotion.scaleButtonPress,
                          onTap: _saving ? null : _cancelCrop,
                          builder: (_, _, _) => Center(
                            child: Text(
                              l10n.cancel,
                              style: const TextStyle(
                                fontSize: 14.5,
                                fontWeight: FontWeight.w700,
                                color: Colors.white,
                              ),
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 14),
                      Expanded(
                        child: WindChimeTactileButton(
                          height: 46,
                          borderRadius: BorderRadius.circular(23),
                          pressedScale: WindChimeMotion.scaleButtonPress,
                          onTap: _saving ? null : () => unawaited(_confirmCrop()),
                          builder: (_, _, _) => WindChimeGlassContainer(
                            height: 46,
                            borderRadius: BorderRadius.circular(23),
                            surfaceTint: glass.accentColor.withValues(
                              alpha: 0.45,
                            ),
                            alignment: Alignment.center,
                            child: _saving
                                ? const SizedBox(
                                    width: 18,
                                    height: 18,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                      color: Colors.white,
                                    ),
                                  )
                                : Text(
                                    l10n.avatarCropConfirm,
                                    style: const TextStyle(
                                      fontSize: 14.5,
                                      fontWeight: FontWeight.w700,
                                      color: Colors.white,
                                    ),
                                  ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _AvatarCropOverlayPainter extends CustomPainter {
  const _AvatarCropOverlayPainter({
    required this.cropSize,
    required this.accentColor,
    required this.gridAlpha,
  });

  final double cropSize;
  final Color accentColor;
  final double gridAlpha;

  @override
  void paint(Canvas canvas, Size size) {
    final cropRect = Rect.fromCenter(
      center: Offset(size.width / 2.0, size.height / 2.0),
      width: cropSize,
      height: cropSize,
    );

    // 1. Darken outside the 1:1 square
    final outerPath = Path()
      ..fillType = PathFillType.evenOdd
      ..addRect(Offset.zero & size)
      ..addRect(cropRect);
    canvas.drawPath(
      outerPath,
      Paint()..color = const Color.fromRGBO(0, 0, 0, 0.64),
    );

    // 2. Subtle secondary dim on the 4 corners between 1:1 square & inscribed circular crest
    final cornerPath = Path()
      ..fillType = PathFillType.evenOdd
      ..addRect(cropRect)
      ..addOval(cropRect);
    canvas.drawPath(
      cornerPath,
      Paint()..color = const Color.fromRGBO(0, 0, 0, 0.28),
    );

    // 3. Rule-of-thirds 3×3 grid inside 1:1 square
    final gridPaint = Paint()
      ..color = Colors.white.withValues(alpha: gridAlpha)
      ..strokeWidth = 0.8
      ..style = PaintingStyle.stroke;
    final third = cropSize / 3.0;
    for (int i = 1; i <= 2; i++) {
      final dx = cropRect.left + third * i;
      final dy = cropRect.top + third * i;
      canvas.drawLine(
        Offset(dx, cropRect.top),
        Offset(dx, cropRect.bottom),
        gridPaint,
      );
      canvas.drawLine(
        Offset(cropRect.left, dy),
        Offset(cropRect.right, dy),
        gridPaint,
      );
    }

    // 4. Crisp 1:1 square border + accent corner brackets
    canvas.drawRect(
      cropRect,
      Paint()
        ..color = Colors.white.withValues(alpha: 0.72)
        ..strokeWidth = 1.2
        ..style = PaintingStyle.stroke,
    );

    final bracketPaint = Paint()
      ..color = accentColor
      ..strokeWidth = 3.0
      ..strokeCap = StrokeCap.round
      ..style = PaintingStyle.stroke;
    const double len = 20.0;
    // Top-left
    canvas.drawLine(
      cropRect.topLeft,
      cropRect.topLeft + const Offset(len, 0),
      bracketPaint,
    );
    canvas.drawLine(
      cropRect.topLeft,
      cropRect.topLeft + const Offset(0, len),
      bracketPaint,
    );
    // Top-right
    canvas.drawLine(
      cropRect.topRight,
      cropRect.topRight + const Offset(-len, 0),
      bracketPaint,
    );
    canvas.drawLine(
      cropRect.topRight,
      cropRect.topRight + const Offset(0, len),
      bracketPaint,
    );
    // Bottom-left
    canvas.drawLine(
      cropRect.bottomLeft,
      cropRect.bottomLeft + const Offset(len, 0),
      bracketPaint,
    );
    canvas.drawLine(
      cropRect.bottomLeft,
      cropRect.bottomLeft + const Offset(0, -len),
      bracketPaint,
    );
    // Bottom-right
    canvas.drawLine(
      cropRect.bottomRight,
      cropRect.bottomRight + const Offset(-len, 0),
      bracketPaint,
    );
    canvas.drawLine(
      cropRect.bottomRight,
      cropRect.bottomRight + const Offset(0, -len),
      bracketPaint,
    );

    // 5. Inscribed circle preview guide matching Settings 96×96 circular crest
    canvas.drawOval(
      cropRect,
      Paint()
        ..color = Colors.white.withValues(alpha: 0.90)
        ..strokeWidth = 1.4
        ..style = PaintingStyle.stroke,
    );
  }

  @override
  bool shouldRepaint(covariant _AvatarCropOverlayPainter oldDelegate) {
    return oldDelegate.cropSize != cropSize ||
        oldDelegate.accentColor != accentColor ||
        oldDelegate.gridAlpha != gridAlpha;
  }
}
