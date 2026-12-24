import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:windchime/ui/fluid_ui/widgets/ambient_cover_backdrop.dart';

/// Immutable pre-blurred full-viewport cover snapshot used to render secondary
/// frosted glass inside `ShaderMask` (`WindChimeFeatherMask`) regions without
/// `ShaderMask`'s offscreen `saveLayer` blocking `BackdropFilter` sampling.
@immutable
class BakedBackdropSnapshot {
  const BakedBackdropSnapshot({
    required this.image,
    required this.viewportSize,
  });

  final ui.Image image;
  final Size viewportSize;
}

/// Inherited scope exposing the shell's full-viewport backdrop reference box
/// and pre-blurred `sigma=10` cover texture (ONLY allocated while `blur <= 10`).
class WindChimeFrostedBackdropScope extends InheritedWidget {
  const WindChimeFrostedBackdropScope({
    super.key,
    required this.backdropKey,
    required this.snapshotListenable,
    this.extraRepaintListenable,
    required super.child,
  });

  final GlobalKey backdropKey;
  final ValueListenable<BakedBackdropSnapshot?> snapshotListenable;
  final Listenable? extraRepaintListenable;

  static WindChimeFrostedBackdropScope? maybeOf(BuildContext context) {
    return context
        .dependOnInheritedWidgetOfExactType<WindChimeFrostedBackdropScope>();
  }

  @override
  bool updateShouldNotify(covariant WindChimeFrostedBackdropScope oldWidget) {
    return oldWidget.backdropKey != backdropKey ||
        oldWidget.snapshotListenable != snapshotListenable ||
        oldWidget.extraRepaintListenable != extraRepaintListenable;
  }
}

/// Manages baking a single GPU-cached `sigma=10` blurred full-viewport cover
/// texture ONLY when secondary frosted glass is active (`blurIntensity <= 10`).
///
/// When `blurIntensity > 10`, the texture is immediately disposed (0 bytes VRAM)
/// so components inside feathered scroll lists match all other glass surfaces
/// with zero blur.
class WindChimeFrostedBackdropHost extends StatefulWidget {
  const WindChimeFrostedBackdropHost({
    super.key,
    required this.coverPath,
    required this.blurIntensity,
    required this.backdropKey,
    this.extraRepaintListenable,
    required this.child,
  });

  final String? coverPath;
  final double blurIntensity;
  final GlobalKey backdropKey;
  final Listenable? extraRepaintListenable;
  final Widget child;

  @override
  State<WindChimeFrostedBackdropHost> createState() =>
      _WindChimeFrostedBackdropHostState();
}

class _WindChimeFrostedBackdropHostState
    extends State<WindChimeFrostedBackdropHost> {
  final ValueNotifier<BakedBackdropSnapshot?> _snapshot =
      ValueNotifier<BakedBackdropSnapshot?>(null);

  String? _bakedKey;
  int _bakeEpoch = 0;

  bool get _needsSecondaryBlur => widget.blurIntensity <= 10.0;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncBakeState();
  }

  @override
  void didUpdateWidget(covariant WindChimeFrostedBackdropHost oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.coverPath != widget.coverPath ||
        (oldWidget.blurIntensity <= 10.0) != _needsSecondaryBlur) {
      _syncBakeState();
    }
  }

  @override
  void dispose() {
    _bakeEpoch++;
    final old = _snapshot.value;
    _snapshot.value = null;
    old?.image.dispose();
    _snapshot.dispose();
    super.dispose();
  }

  void _clearSnapshot() {
    _bakeEpoch++;
    _bakedKey = null;
    final old = _snapshot.value;
    if (old != null) {
      _snapshot.value = null;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        old.image.dispose();
      });
    }
  }

  void _syncBakeState() {
    if (!_needsSecondaryBlur) {
      _clearSnapshot();
      return;
    }
    final viewportSize = MediaQuery.sizeOf(context);
    if (viewportSize.width < 1.0 || viewportSize.height < 1.0) return;

    final pathKey = widget.coverPath?.isNotEmpty == true
        ? widget.coverPath!
        : '__default_cd__';
    final nextKey =
        '$pathKey@${viewportSize.width.round()}x${viewportSize.height.round()}';
    if (_bakedKey == nextKey) return;

    _bakedKey = nextKey;
    final epoch = ++_bakeEpoch;
    unawaited(_bakeCoverImage(widget.coverPath, viewportSize, epoch));
  }

  Future<Uint8List> _loadCoverBytes(String? coverPath) async {
    if (coverPath != null && coverPath.isNotEmpty) {
      try {
        final file = File(coverPath);
        if (await file.exists()) {
          final bytes = await file.readAsBytes();
          if (bytes.isNotEmpty) return bytes;
        }
      } catch (_) {
        // Fall through to bundled default CD artwork
      }
    }
    final asset = await rootBundle.load(kWindChimeDefaultCdAsset);
    return asset.buffer.asUint8List(asset.offsetInBytes, asset.lengthInBytes);
  }

  Future<void> _bakeCoverImage(
    String? coverPath,
    Size viewportSize,
    int epoch,
  ) async {
    ui.Image? srcImage;
    ui.Image? bakedImage;
    try {
      final bytes = await _loadCoverBytes(coverPath);
      if (!mounted || epoch != _bakeEpoch) return;

      final codec = await ui.instantiateImageCodec(bytes, targetWidth: 720);
      try {
        final frame = await codec.getNextFrame();
        srcImage = frame.image;
      } finally {
        codec.dispose();
      }
      if (!mounted || epoch != _bakeEpoch) {
        srcImage.dispose();
        return;
      }

      // Bake at 1x logical viewport resolution (clamped to <= 960px longest side):
      // visually identical under sigma=10 blur while keeping VRAM ~1.3 MB.
      final maxSide = viewportSize.longestSide;
      final scale = maxSide > 960.0 ? (960.0 / maxSide) : 1.0;
      final bakeW = (viewportSize.width * scale).round().clamp(1, 960);
      final bakeH = (viewportSize.height * scale).round().clamp(1, 960);
      final bakeSize = Size(bakeW.toDouble(), bakeH.toDouble());

      final srcSize = Size(
        srcImage.width.toDouble(),
        srcImage.height.toDouble(),
      );
      final fitted = applyBoxFit(BoxFit.cover, srcSize, bakeSize);
      final srcRect = Alignment.center.inscribe(
        fitted.source,
        Offset.zero & srcSize,
      );
      final dstRect = Alignment.center.inscribe(
        fitted.destination,
        Offset.zero & bakeSize,
      );

      final blurSigma = 10.0 * scale;
      final recorder = ui.PictureRecorder();
      final canvas = Canvas(recorder, Offset.zero & bakeSize);
      canvas.saveLayer(
        Offset.zero & bakeSize,
        Paint()
          ..imageFilter = ui.ImageFilter.blur(
            sigmaX: blurSigma,
            sigmaY: blurSigma,
            tileMode: TileMode.clamp,
          ),
      );
      canvas.drawImageRect(
        srcImage,
        srcRect,
        dstRect,
        Paint()..filterQuality = FilterQuality.medium,
      );
      canvas.restore();

      final picture = recorder.endRecording();
      try {
        bakedImage = await picture.toImage(bakeW, bakeH);
      } finally {
        picture.dispose();
      }
      srcImage.dispose();
      srcImage = null;

      if (!mounted || epoch != _bakeEpoch) {
        bakedImage.dispose();
        return;
      }

      final old = _snapshot.value;
      _snapshot.value = BakedBackdropSnapshot(
        image: bakedImage,
        viewportSize: viewportSize,
      );
      bakedImage = null;
      if (old != null) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          old.image.dispose();
        });
      }
    } catch (_) {
      srcImage?.dispose();
      bakedImage?.dispose();
    }
  }

  @override
  Widget build(BuildContext context) {
    return WindChimeFrostedBackdropScope(
      backdropKey: widget.backdropKey,
      snapshotListenable: _snapshot,
      extraRepaintListenable: widget.extraRepaintListenable,
      child: widget.child,
    );
  }
}

/// Paints the exact viewport-aligned slice of [WindChimeFrostedBackdropScope]'s
/// pre-blurred cover image clipped to [borderRadius], then paints [child] on top.
///
/// Because this draws a cached GPU texture rather than reading back the live
/// framebuffer via `BackdropFilter`, it composes seamlessly INSIDE `ShaderMask`
/// (`WindChimeFeatherMask`) and `AnimatedOpacity` with 100% intact vertical
/// fade-out edges and zero per-card GPU readback stalls!
class WindChimeViewportBlurredFill extends StatefulWidget {
  const WindChimeViewportBlurredFill({
    super.key,
    required this.borderRadius,
    required this.scope,
    required this.child,
  });

  final BorderRadius borderRadius;
  final WindChimeFrostedBackdropScope scope;
  final Widget child;

  @override
  State<WindChimeViewportBlurredFill> createState() =>
      _WindChimeViewportBlurredFillState();
}

class _WindChimeViewportBlurredFillState
    extends State<WindChimeViewportBlurredFill> {
  ScrollPosition? _scrollPosition;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _scrollPosition = Scrollable.maybeOf(context)?.position;
  }

  @override
  Widget build(BuildContext context) {
    final repaint = Listenable.merge([
      widget.scope.snapshotListenable,
      ?_scrollPosition,
      ?widget.scope.extraRepaintListenable,
    ]);
    return _ViewportBlurredRenderWidget(
      borderRadius: widget.borderRadius,
      backdropKey: widget.scope.backdropKey,
      snapshotListenable: widget.scope.snapshotListenable,
      repaint: repaint,
      child: widget.child,
    );
  }
}

class _ViewportBlurredRenderWidget extends SingleChildRenderObjectWidget {
  const _ViewportBlurredRenderWidget({
    required this.borderRadius,
    required this.backdropKey,
    required this.snapshotListenable,
    required this.repaint,
    required super.child,
  });

  final BorderRadius borderRadius;
  final GlobalKey backdropKey;
  final ValueListenable<BakedBackdropSnapshot?> snapshotListenable;
  final Listenable repaint;

  @override
  _RenderViewportBlurredFill createRenderObject(BuildContext context) {
    return _RenderViewportBlurredFill(
      borderRadius,
      backdropKey,
      snapshotListenable,
      repaint,
    );
  }

  @override
  void updateRenderObject(
    BuildContext context,
    covariant _RenderViewportBlurredFill renderObject,
  ) {
    renderObject
      ..borderRadius = borderRadius
      ..backdropKey = backdropKey
      ..snapshotListenable = snapshotListenable
      ..repaint = repaint
      // Always refresh paint on parent widget updates (e.g. horizontal row swipe / slide).
      ..markNeedsPaint();
  }
}

class _RenderViewportBlurredFill extends RenderProxyBox {
  _RenderViewportBlurredFill(
    this._borderRadius,
    this._backdropKey,
    this._snapshotListenable,
    this._repaint,
  );

  BorderRadius _borderRadius;
  GlobalKey _backdropKey;
  ValueListenable<BakedBackdropSnapshot?> _snapshotListenable;
  Listenable _repaint;

  set borderRadius(BorderRadius value) {
    if (_borderRadius == value) return;
    _borderRadius = value;
    markNeedsPaint();
  }

  set backdropKey(GlobalKey value) {
    if (_backdropKey == value) return;
    _backdropKey = value;
    markNeedsPaint();
  }

  set snapshotListenable(ValueListenable<BakedBackdropSnapshot?> value) {
    if (_snapshotListenable == value) return;
    _snapshotListenable = value;
    markNeedsPaint();
  }

  set repaint(Listenable value) {
    if (_repaint == value) return;
    if (attached) {
      _repaint.removeListener(markNeedsPaint);
    }
    _repaint = value;
    if (attached) {
      _repaint.addListener(markNeedsPaint);
    }
  }

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _repaint.addListener(markNeedsPaint);
  }

  @override
  void detach() {
    _repaint.removeListener(markNeedsPaint);
    super.detach();
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    final snapshot = _snapshotListenable.value;
    final backdropBox =
        _backdropKey.currentContext?.findRenderObject() as RenderBox?;
    if (snapshot != null &&
        backdropBox != null &&
        backdropBox.attached &&
        backdropBox.hasSize &&
        !size.isEmpty) {
      final transform = getTransformTo(backdropBox);
      final inv = Matrix4.tryInvert(transform);
      if (inv != null) {
        final canvas = context.canvas;
        final rrect = _borderRadius.toRRect(offset & size);
        canvas.save();
        canvas.clipRRect(rrect);
        canvas.translate(offset.dx, offset.dy);
        canvas.transform(inv.storage);
        final src = Rect.fromLTWH(
          0,
          0,
          snapshot.image.width.toDouble(),
          snapshot.image.height.toDouble(),
        );
        final dst = Offset.zero & backdropBox.size;
        canvas.drawImageRect(
          snapshot.image,
          src,
          dst,
          Paint()..filterQuality = FilterQuality.medium,
        );
        canvas.restore();
      }
    }
    super.paint(context, offset);
  }
}
