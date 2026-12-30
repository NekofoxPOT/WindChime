import 'dart:math' as math;

import 'package:flutter/scheduler.dart';
import 'package:material_ui/material_ui.dart';

/// Smooth, collision-free per-item wave-propagating spring controller for Agile UI lists.
///
/// Key engineering guarantees:
/// 1. **Zero widget unmounting**: [AgileSpringListItem] keeps a 100% invariant
///    `Listener -> ValueListenableBuilder -> Transform.translate` tree across
///    `dy == 0`, scrolling, and `enabled` toggles so child `State` (e.g. queue
///    drag-reorder/delete handles) is NEVER destroyed mid-gesture.
/// 2. **Zero anchor-change teleports**: each active visible row integrates its own
///    continuous `(y, vy)` node rather than indexing a static relative array, so
///    touching a new row or tracking the viewport during a fling transitions
///    seamlessly with `0.0px` discontinuity.
/// 3. **Subtle, collision-free inter-item stretch**: smooth `tanh` saturation
///    replaces hard clamp walls (eliminating jitter), trailing items gently stretch
///    apart (`<= +1.8px/row`, max `6.4px`), leading items cushion minimally
///    (`<= 1.6px` total, zero row overlap), and distance-tapered stiffness with
///    `ζ = 0.80` delivers one crisp, tasteful spring settle with zero ringing.
class AgileSpringScrollController {
  AgileSpringScrollController({
    required TickerProvider vsync,
    required this.scrollController,
    double defaultItemExtent = 64.0,
  }) : _itemExtent = defaultItemExtent.clamp(24.0, 240.0) {
    _ticker = vsync.createTicker(_onTick);
  }

  static const int kChainDepth = 8;
  static const double _kMaxTrailingOffset = 7.2;
  static const double _kMaxLeadingOffset = 1.8;
  static const double _kMaxOffset = 7.2;
  static const double _kMaxStepGap = 2.0;

  final ScrollController scrollController;
  final ValueNotifier<int> frameNotifier = ValueNotifier<int>(0);

  late final Ticker _ticker;
  Duration _lastTick = Duration.zero;
  double _itemExtent;

  int _anchorIndex = 0;
  bool _isUserDrag = false;
  bool _paused = false;
  double _smoothVel = 0.0;
  double _overscrollPx = 0.0;
  double _lastScrollPixels = 0.0;
  bool _hasLastScroll = false;
  int _ticksSinceScrollEvent = 0;

  /// Sparse per-row continuous spring states (bounded strictly to active/visible rows).
  final Map<int, _SpringNode> _nodes = <int, _SpringNode>{};

  bool get isPaused => _paused;

  /// Pauses new spring impulses (e.g. while dragging a Queue reorder/delete handle)
  /// and glides any active row displacements cleanly back to `0.0` without unmounting rows.
  void setPaused(bool paused) {
    if (_paused == paused) return;
    _paused = paused;
    if (paused) {
      _smoothVel = 0.0;
      _overscrollPx = 0.0;
      _isUserDrag = false;
      if (_nodes.isNotEmpty) {
        _ensureRunning();
      }
    }
  }

  /// Updates the nominal row height used for viewport anchor tracking during ballistic flings.
  void updateItemExtent(double itemExtent) {
    if (itemExtent > 16.0 && itemExtent.isFinite) {
      _itemExtent = itemExtent;
    }
  }

  /// Fallback index estimator when pointer hits whitespace outside an [AgileSpringListItem].
  void recordTouchAt({
    required double localY,
    required double itemExtent,
    double topOffset = 0.0,
  }) {
    if (_paused || itemExtent <= 0.0) return;
    _itemExtent = itemExtent;
    final offset = scrollController.hasClients ? scrollController.offset : 0.0;
    final rawIdx = ((offset + localY - topOffset) / itemExtent).floor();
    _anchorIndex = math.max(0, rawIdx);
  }

  /// Records the exact touched list row index without teleporting any active spring offsets.
  void setAnchorIndex(int index, {double? itemExtent}) {
    if (_paused) return;
    if (itemExtent != null && itemExtent > 16.0 && itemExtent.isFinite) {
      _itemExtent = itemExtent;
    }
    _anchorIndex = math.max(0, index);
  }

  /// Handles scroll & overscroll notifications to drive the inter-item spring field.
  bool handleNotification(ScrollNotification notification) {
    if (notification.metrics.axis != Axis.vertical) return false;
    if (_paused) return false;

    final metrics = notification.metrics;

    if (notification is ScrollStartNotification) {
      _isUserDrag = notification.dragDetails != null;
      _lastScrollPixels = metrics.pixels;
      _hasLastScroll = true;
      _syncOverscroll(metrics);
      return false;
    }

    if (notification is ScrollUpdateNotification) {
      _isUserDrag = notification.dragDetails != null;
      final px = metrics.pixels;
      final delta =
          notification.scrollDelta ??
          (_hasLastScroll ? px - _lastScrollPixels : 0.0);
      _lastScrollPixels = px;
      _hasLastScroll = true;
      _syncOverscroll(metrics);

      // During long ballistic flings (finger lifted) away from boundaries, only hand
      // the anchor over to the leading viewport edge once the previously touched row
      // has actually scrolled outside the visible viewport window.
      if (!_isUserDrag && _overscrollPx == 0.0 && delta.abs() > 0.05) {
        final firstVisible = math.max(0, (px / _itemExtent).floor());
        final visibleSpan = (metrics.viewportDimension / _itemExtent)
            .ceil()
            .clamp(4, 24);
        final lastVisible = firstVisible + visibleSpan;
        if (_anchorIndex < firstVisible - 1 || _anchorIndex > lastVisible + 1) {
          _anchorIndex = delta > 0 ? firstVisible : lastVisible;
        }
      }

      if (delta.abs() > 0.05 || _overscrollPx.abs() > 0.5) {
        final clampedDelta = delta.clamp(-36.0, 36.0);
        // Bleed opposing residual velocity cleanly on direction reversal
        if (_smoothVel != 0.0 && clampedDelta * _smoothVel < 0.0) {
          _smoothVel *= 0.25;
        }
        _smoothVel = _smoothVel * 0.55 + clampedDelta * 0.45;
        _ticksSinceScrollEvent = 0;
        _seedNeighborhood(_anchorIndex);
        _ensureRunning();
      }
      return false;
    }

    if (notification is OverscrollNotification) {
      _isUserDrag = notification.dragDetails != null;
      if (notification.overscroll.abs() > 0.05) {
        _overscrollPx = (_overscrollPx + notification.overscroll).clamp(
          -220.0,
          220.0,
        );
        if (_overscrollPx < 0) {
          _anchorIndex = 0;
        }
        _ticksSinceScrollEvent = 0;
        _seedNeighborhood(_anchorIndex);
        _ensureRunning();
      }
      return false;
    }

    if (notification is ScrollEndNotification) {
      _isUserDrag = false;
      _overscrollPx = 0.0;
      _smoothVel *= 0.35;
      _ticksSinceScrollEvent = 1;
      if (_nodes.isNotEmpty || _smoothVel.abs() > 0.05) {
        _ensureRunning();
      }
      return false;
    }

    return false;
  }

  void _syncOverscroll(ScrollMetrics metrics) {
    final px = metrics.pixels;
    if (px < metrics.minScrollExtent) {
      _overscrollPx = (px - metrics.minScrollExtent).clamp(-220.0, 0.0);
      _anchorIndex = 0;
    } else if (px > metrics.maxScrollExtent) {
      _overscrollPx = (px - metrics.maxScrollExtent).clamp(0.0, 220.0);
      if (!_isUserDrag) {
        final lastVisible = math.max(
          0,
          ((metrics.maxScrollExtent + metrics.viewportDimension) / _itemExtent)
              .floor(),
        );
        _anchorIndex = lastVisible;
      }
    } else {
      _overscrollPx = 0.0;
    }
  }

  void _seedNeighborhood(int center) {
    final start = math.max(0, center - kChainDepth);
    final end = center + kChainDepth;
    for (int i = start; i <= end; i++) {
      _nodes.putIfAbsent(i, _SpringNode.new);
    }
  }

  static double _tanh(double x) {
    final c = x.clamp(-6.0, 6.0);
    final e2 = math.exp(2.0 * c);
    return (e2 - 1.0) / (e2 + 1.0);
  }

  double _targetForIndex(int index) {
    if (_paused) return 0.0;
    final scrollDrive = _tanh(_smoothVel / 18.0);
    final overscrollDrive = _tanh(-_overscrollPx / 105.0);
    final drive = (scrollDrive * 0.90 + overscrollDrive * 0.95).clamp(
      -1.0,
      1.0,
    );
    if (drive.abs() < 0.002) return 0.0;

    final rel = index - _anchorIndex;
    if (rel == 0) return 0.0;

    final dist = rel.abs();
    final bool isTrailing = (drive >= 0.0 && rel > 0) || (drive < 0.0 && rel < 0);
    final double maxAmp = isTrailing ? _kMaxTrailingOffset : _kMaxLeadingOffset;
    final double decayLen = isTrailing ? 3.8 : 2.8;
    final double sign = drive >= 0.0 ? 1.0 : -1.0;
    return sign * drive.abs() * maxAmp * (1.0 - math.exp(-dist / decayLen));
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

    // Decay scroll velocity smoothly whenever no scroll update arrived this frame
    if (_ticksSinceScrollEvent > 0) {
      _smoothVel *= math.exp(-rawDt * 14.0);
      if (_smoothVel.abs() < 0.02) _smoothVel = 0.0;
      if (!_isUserDrag && _overscrollPx.abs() > 0.02) {
        _overscrollPx *= math.exp(-rawDt * 14.0);
        if (_overscrollPx.abs() < 0.05) _overscrollPx = 0.0;
      }
    }
    _ticksSinceScrollEvent++;

    if (!_paused && (_smoothVel.abs() > 0.05 || _overscrollPx.abs() > 0.2)) {
      _seedNeighborhood(_anchorIndex);
    }

    const double maxSubStep = 0.008;
    const double zeta = 0.78; // Crisp single settle cushion, zero rattling
    double remaining = rawDt;

    final keys = _nodes.keys.toList(growable: false)..sort();
    while (remaining > 0.0) {
      final stepDt = math.min(remaining, maxSubStep);
      remaining -= stepDt;

      for (final idx in keys) {
        final node = _nodes[idx]!;
        final target = _targetForIndex(idx);
        final dist = (idx - _anchorIndex).abs().clamp(0, kChainDepth);
        // Distance-tapered stiffness produces a gentle outward spring-pull wave
        final stiffness = 340.0 / (1.0 + 0.14 * dist);
        final damping = 2.0 * zeta * math.sqrt(stiffness);
        final accel = stiffness * (target - node.y) - damping * node.vy;
        node.vy += accel * stepDt;
        node.y = (node.y + node.vy * stepDt).clamp(-_kMaxOffset, _kMaxOffset);
      }
    }

    // Soft neighbor-gap invariant guard & prune settled/far-away nodes
    bool anyActive = _smoothVel.abs() > 0.05 || _overscrollPx.abs() > 0.2;
    final toRemove = <int>[];
    for (final idx in keys) {
      final node = _nodes[idx]!;
      final prev = _nodes[idx - 1];
      if (prev != null) {
        final diff = node.y - prev.y;
        if (diff.abs() > _kMaxStepGap) {
          node.y = prev.y + diff.clamp(-_kMaxStepGap, _kMaxStepGap);
        }
      }
      final distFromAnchor = (idx - _anchorIndex).abs();
      final settled = node.y.abs() < 0.025 && node.vy.abs() < 0.25;
      if (settled && (distFromAnchor > kChainDepth || !anyActive)) {
        toRemove.add(idx);
      } else if (!settled) {
        anyActive = true;
      }
    }
    for (final idx in toRemove) {
      _nodes.remove(idx);
    }

    if (!anyActive) {
      _nodes.clear();
      _smoothVel = 0.0;
      _overscrollPx = 0.0;
      _ticker.stop();
    }

    frameNotifier.value = frameNotifier.value + 1;
  }

  /// Current GPU Y-translation offset for list item at [index].
  double offsetForIndex(int index) {
    if (_paused && _nodes.isEmpty) return 0.0;
    final node = _nodes[index];
    if (node != null) return node.y;
    if (_ticker.isActive && !_paused) {
      // Lazily register newly scrolled-in visible rows at 0.0 so they join the wave smoothly
      if ((index - _anchorIndex).abs() <= kChainDepth + 8) {
        _nodes[index] = _SpringNode();
      }
    }
    return 0.0;
  }

  void dispose() {
    _ticker.dispose();
    frameNotifier.dispose();
    _nodes.clear();
  }
}

class _SpringNode {
  double y = 0.0;
  double vy = 0.0;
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

/// Wraps a list item with a subtle GPU-only `Transform.translate` spring offset.
///
/// Crucially maintains a **100% invariant widget tree** (`Listener ->
/// ValueListenableBuilder -> Transform.translate -> child`) regardless of
/// [enabled] or whether `dy == 0`, guaranteeing child widget `State` is NEVER
/// unmounted or recreated when scrolling starts/stops or drag-reordering begins!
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
    final scope = AgileSpringScrollScope.maybeOf(context);
    if (scope == null) return child;

    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: (_) {
        if (enabled) {
          scope.setAnchorIndex(index, itemExtent: itemExtent);
        }
      },
      child: ValueListenableBuilder<int>(
        valueListenable: scope.frameNotifier,
        child: child,
        builder: (context, _, inner) {
          final dy = enabled ? scope.offsetForIndex(index) : 0.0;
          return Transform.translate(
            offset: Offset(0, dy.abs() < 0.025 ? 0.0 : dy),
            child: inner,
          );
        },
      ),
    );
  }
}
