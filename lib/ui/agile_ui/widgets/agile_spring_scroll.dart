import 'dart:math' as math;

import 'package:flutter/scheduler.dart';
import 'package:material_ui/material_ui.dart';

/// Genuine Huawei EMUI 11-style touch-anchored chained spring-damper scroll controller
/// (`链式滚动` — 灵动 #6, tuned in Phase 4 for tighter amplitude, faster propagation, and
/// crisp direction-reversal damping during rapid erratic swipes).
///
/// The touched item (`anchorIndex`) sticks 1:1 beneath the user's finger (`u[0] == 0`),
/// while neighboring items above and below couple through a critically damped mass-spring
/// chain (`k = 680, tether = 140, c = 48`) purely on the GPU via `Transform.translate`.
class AgileSpringScrollController {
  AgileSpringScrollController({
    required TickerProvider vsync,
    required this.scrollController,
  }) {
    _ticker = vsync.createTicker(_onTick);
  }

  static const int kChainDepth = 8;
  static const double _kMaxOffset = 7.5;
  static const double _kMaxStepGap = 2.2;

  final ScrollController scrollController;
  final ValueNotifier<int> frameNotifier = ValueNotifier<int>(0);

  late final Ticker _ticker;
  Duration _lastTick = Duration.zero;
  int _anchorIndex = 0;

  // Chain displacements and velocities indexed by distance |i - anchorIndex| in [0..kChainDepth].
  // _u[0] is always pinned to 0.0 (the touched anchor element stays glued to finger).
  final List<double> _u = List<double>.filled(kChainDepth + 1, 0.0);
  final List<double> _v = List<double>.filled(kChainDepth + 1, 0.0);

  double _lastScrollPixels = 0.0;
  bool _hasLastScroll = false;
  double _lastDirSign = 0.0;

  /// Records the list item index beneath the user's finger on pointer-down so the
  /// chain stretches and compresses symmetrically outward from that exact row.
  void recordTouchAt({
    required double localY,
    required double itemExtent,
    double topOffset = 0.0,
  }) {
    if (itemExtent <= 0.0) return;
    final offset = scrollController.hasClients ? scrollController.offset : 0.0;
    final rawIdx = ((offset + localY - topOffset) / itemExtent).floor();
    _anchorIndex = math.max(0, rawIdx);
  }

  /// Explicit anchor setter for variable-height lists (e.g. Settings cards).
  void setAnchorIndex(int index) {
    _anchorIndex = math.max(0, index);
  }

  /// Handles scroll & overscroll notifications to inject inertial lag along the spring chain.
  bool handleNotification(ScrollNotification notification) {
    if (notification.metrics.axis != Axis.vertical) return false;

    if (notification is ScrollStartNotification) {
      _lastScrollPixels = notification.metrics.pixels;
      _hasLastScroll = true;
      return false;
    }

    if (notification is ScrollUpdateNotification) {
      final px = notification.metrics.pixels;
      final delta =
          notification.scrollDelta ??
          (_hasLastScroll ? px - _lastScrollPixels : 0.0);
      _lastScrollPixels = px;
      _hasLastScroll = true;
      if (delta.abs() > 0.05) {
        _injectLag((delta * 0.21).clamp(-5.0, 5.0));
      }
      return false;
    }

    if (notification is OverscrollNotification) {
      if (notification.overscroll.abs() > 0.05) {
        _injectLag((notification.overscroll * 0.30).clamp(-6.0, 6.0));
      }
      return false;
    }

    return false;
  }

  void _injectLag(double lagDelta) {
    final double dirSign = lagDelta > 0 ? 1.0 : -1.0;
    // Bleed opposing residual velocity & displacement on direction reversal so erratic
    // back-and-forth scrolling stays neat without colliding out-of-phase waves.
    if (_lastDirSign != 0.0 && dirSign != _lastDirSign) {
      for (int k = 1; k <= kChainDepth; k++) {
        if (_v[k] * dirSign < 0) _v[k] *= 0.30;
        if (_u[k] * dirSign < 0) _u[k] *= 0.50;
      }
    }
    _lastDirSign = dirSign;

    _u[0] = 0.0;
    _v[0] = 0.0;
    for (int k = 1; k <= kChainDepth; k++) {
      // Decaying spatial impulse outward from anchor prevents chaotic far-field flapping
      final double weight =
          (0.75 + 0.25 * math.min(1.0, k / 2.0)) * math.exp(-(k - 1) * 0.16);
      final double rawNext = _u[k] + lagDelta * weight;
      _u[k] = rawNext
          .clamp(_u[k - 1] - _kMaxStepGap, _u[k - 1] + _kMaxStepGap)
          .clamp(-_kMaxOffset, _kMaxOffset);
    }
    _ensureRunning();
  }

  void _ensureRunning() {
    if (!_ticker.isActive) {
      _lastTick = Duration.zero;
      _ticker.start();
    }
  }

  void _onTick(Duration elapsed) {
    final double rawDt = _lastTick == Duration.zero
        ? (1.0 / 60.0)
        : ((elapsed - _lastTick).inMicroseconds / 1000000.0).clamp(
            0.001,
            0.033,
          );
    _lastTick = elapsed;

    // Sub-step physics for unconditional numerical stability on 60Hz / 90Hz / 120Hz panels
    const double maxSubStep = 0.006;
    const double stiffness = 680.0;
    const double anchorTether = 140.0;
    const double damping = 36.0;
    double remaining = rawDt;
    bool anyActive = false;

    while (remaining > 0.0) {
      final stepDt = math.min(remaining, maxSubStep);
      remaining -= stepDt;
      anyActive = false;
      _u[0] = 0.0;
      _v[0] = 0.0;
      for (int k = 1; k <= kChainDepth; k++) {
        final accel =
            stiffness * (_u[k - 1] - _u[k]) -
            anchorTether * _u[k] -
            damping * _v[k];
        _v[k] += accel * stepDt;
        _u[k] = (_u[k] + _v[k] * stepDt)
            .clamp(_u[k - 1] - _kMaxStepGap, _u[k - 1] + _kMaxStepGap)
            .clamp(-_kMaxOffset, _kMaxOffset);
        if (_u[k].abs() > 0.04 || _v[k].abs() > 0.35) {
          anyActive = true;
        }
      }
    }

    if (!anyActive) {
      for (int k = 1; k <= kChainDepth; k++) {
        _u[k] = 0.0;
        _v[k] = 0.0;
      }
      _lastDirSign = 0.0;
      _ticker.stop();
    }

    frameNotifier.value = frameNotifier.value + 1;
  }

  /// Current GPU Y-translation offset for list item at [index].
  double offsetForIndex(int index) {
    final dist = (index - _anchorIndex).abs();
    final slot = dist > kChainDepth ? kChainDepth : dist;
    return _u[slot];
  }

  void dispose() {
    _ticker.dispose();
    frameNotifier.dispose();
  }
}

/// Provides an [AgileSpringScrollController] down to virtualized list rows without
/// rebuilding row widgets on scroll frames.
class AgileSpringScrollScope extends InheritedWidget {
  const AgileSpringScrollScope({
    super.key,
    required this.controller,
    required super.child,
  });

  final AgileSpringScrollController controller;

  static AgileSpringScrollController? maybeOf(BuildContext context) {
    return context
        .getInheritedWidgetOfExactType<AgileSpringScrollScope>()
        ?.controller;
  }

  @override
  bool updateShouldNotify(covariant AgileSpringScrollScope oldWidget) {
    return oldWidget.controller != controller;
  }
}

/// Wraps a list item to apply EMUI 11 chained spring-damper translation relative to the
/// touched anchor row (pure GPU `Transform.translate`, zero widget rebuilds).
class AgileSpringListItem extends StatelessWidget {
  const AgileSpringListItem({
    super.key,
    required this.index,
    required this.child,
    this.itemExtent = 64.0,
    this.topOffset = 0.0,
    this.enabled = true,
  });

  final int index;
  final double itemExtent;
  final double topOffset;
  final bool enabled;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (!enabled) return child;
    final scope = AgileSpringScrollScope.maybeOf(context);
    if (scope == null) return child;

    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: (_) => scope.setAnchorIndex(index),
      child: ValueListenableBuilder<int>(
        valueListenable: scope.frameNotifier,
        child: child,
        builder: (context, _, inner) {
          final dy = scope.offsetForIndex(index);
          if (dy.abs() < 0.04) return inner!;
          return Transform.translate(offset: Offset(0, dy), child: inner);
        },
      ),
    );
  }
}
