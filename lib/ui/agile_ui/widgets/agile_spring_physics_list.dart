import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/gestures.dart'
    show PointerScrollEvent, PointerSignalEvent;
import 'package:flutter/scheduler.dart';
import 'package:material_ui/material_ui.dart';
import 'package:windchime/core/platform/windchime_haptics.dart';

/// Finalized cohesive anchor-based spring list UX constants (1:1 from HTML UX spec).
abstract final class AgileSpringListPhysics {
  /// Per-item scroll lag gradient (`dist * 0.08`, capped at [maxResistance]).
  static const double lagPerItem = 0.08;
  static const double maxResistance = 0.45;
  static const double maxOffset = 24.0;

  /// Core damped harmonic oscillator (`k=210, c=21, m=0.6`, 2 substeps, `dt <= 0.032s`).
  static const double stiffness = 210.0;
  static const double damping = 21.0;
  static const double mass = 0.6;
  static const int substeps = 2;
  static const double maxDtSec = 0.032;

  /// Inertia & rubber-band overscroll boundary spring.
  static const double scrollFrictionDecay = 4.4;
  static const double overscrollResistance = 0.34;
  static const double boundaryStiffness = 190.0;
  static const double boundaryDamping = 24.0;

  /// Default row stride (`62px` row + `4px` gap = `66px`).
  static const double itemHeight = 62.0;
  static const double itemGap = 4.0;
  static const double stride = itemHeight + itemGap;

  /// Right-handle drag-to-reorder parameters.
  static const double reorderLiftScale = 1.03;
  static const double autoScrollEdgePx = 58.0;
  static const double autoScrollMaxSpeed = 380.0;
  static const double releaseVelocityInheritance = 0.45;

  /// Dual-axis arbitration & swipe-left delete parameters.
  static const double handleAxisLockDeadzonePx = 6.0;
  static const double horizontalLockRatio = 1.15;
  static const double deleteThresholdPx = 96.0;
  static const double fastFlingMinX = -52.0;
  static const double fastFlingMinVx = -520.0;
}

/// Where horizontal swipe-left delete gestures are triggered.
enum AgileSwipeDeleteTrigger {
  /// Fluid-style: press the right 2-dot handle (`:`) — drag up/down to reorder,
  /// drag left to delete with animated lid-opening trash can. Card body only scrolls/taps.
  handleOnly,

  /// Card-body horizontal swipe triggers delete while right handle only reorders.
  cardBody,

  /// Swipe-delete disabled (scroll & tap only, e.g. File Manager).
  disabled,
}

/// Visual style rendered when swiping a row left to delete.
enum AgileSwipeDeleteVisual {
  /// Progressive crimson row tint + circular animated trash can whose lid swings open (`0° -> 42°`).
  openingTrashBadge,

  /// Full-card rounded red gradient backdrop with hint/armed label.
  fullCardBackdrop,
}

/// Controller allowing parent pages (e.g. Queue header / locate button) to jump
/// smoothly to a target item index while driving the natural spring scroll wave.
class AgileSpringPhysicsListController {
  _AgileSpringPhysicsListState? _state;

  void scrollToIndex(int index) {
    _state?._animateScrollToIndex(index);
  }

  void _attach(_AgileSpringPhysicsListState state) => _state = state;

  void _detach(_AgileSpringPhysicsListState state) {
    if (_state == state) _state = null;
  }
}

/// Handle widget placed on the right side of a row (e.g. Fluid 2-dot `:` handle).
///
/// Captures pointer-down immediately without arena delay; the parent
/// [AgileSpringPhysicsList] performs dual-axis arbitration:
/// - Vertical drag -> lifted spring reorder + edge auto-scroll.
/// - Left horizontal drag (when [AgileSwipeDeleteTrigger.handleOnly]) -> swipe-left
///   delete with animated lid-opening circular trash badge + upward spring reconnection.
class AgileSpringDragHandle extends StatelessWidget {
  const AgileSpringDragHandle({
    super.key,
    required this.itemKey,
    required this.index,
    required this.child,
  });

  final String itemKey;
  final int index;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final host = _AgileSpringListHostScope.maybeOf(context);
    return Listener(
      behavior: HitTestBehavior.opaque,
      onPointerDown: (e) => host?._beginHandleGesture(itemKey, index, e),
      child: child,
    );
  }
}

/// Marks an interactive child button inside a row (e.g. Song Info `ⓘ` or Playlist
/// `⋯` button) so tapping it (< 5px movement) fires ONLY [onTap] without triggering
/// the parent row's `onTapItem`, while vertical dragging (>= 5px) still smoothly
/// scrolls the cohesive spring list using that row as the anchor!
class AgileSpringRowActionTarget extends StatelessWidget {
  const AgileSpringRowActionTarget({
    super.key,
    required this.onTap,
    required this.child,
  });

  final VoidCallback onTap;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final host = _AgileSpringListHostScope.maybeOf(context);
    return Listener(
      behavior: HitTestBehavior.opaque,
      onPointerDown: (e) => host?._markActionTargetTap(e.pointer, onTap),
      child: child,
    );
  }
}

/// Builder for a row's visual content inside [AgileSpringPhysicsList].
///
/// [deleteProgress] (`0.0..1.0`) updates live at 60/120Hz ONLY on the actively
/// swiped row so rows can cleanly adjust text/icon contrast over the crimson tint
/// without rebuilding sibling rows.
typedef AgileSpringCardBuilder =
    Widget Function(
      BuildContext context,
      int index,
      String itemKey,
      bool isDragging,
      bool isSwiping,
      ValueListenable<double> deleteProgress,
    );

/// Pure-native virtualized cohesive anchor-based spring list implementing the
/// finalized HTML UX physics (`visualY = slotY - scrollY + springOffset`) with
/// Fluid-style right 2-dot dual-axis handle (`:` up/down reorder, left delete
/// with animated lid-opening trash can):
///
/// 1. **Anchor-based cohesive spring scroll** on row body vertical drag (`dist=0`
///    tracks finger 1:1 with zero highlight/badge; neighbors lag by `min(0.45, dist*0.08)`
///    using true per-frame `frameDeltaScroll`, clamped `±24px`, `k=210, c=21, m=0.6`).
/// 2. **Right 2-dot handle dual-axis gesture**:
///    - Vertical -> lifts row (`scale 1.03`), swaps slots on midpoint crossing,
///      auto-scrolls near viewport edges (`58px`), settles with `0.45×` release velocity.
///    - Horizontal left -> progressively tints row crimson while a circular animated
///      trash can emerges on the right with its lid rotating open (`0° -> 42°`);
///      past threshold (`-96px`) or fast fling flies out left while remaining items
///      below spring smoothly upward to close the gap.
/// 3. **O(viewport) true virtualization** + **0% idle CPU ticker sleep**.
class AgileSpringPhysicsList extends StatefulWidget {
  const AgileSpringPhysicsList({
    super.key,
    this.controller,
    required this.itemCount,
    required this.keyForIndex,
    required this.itemBuilder,
    this.onEnsureIndexLoaded,
    this.onNearBottom,
    this.onTapItem,
    this.onReorderAdjacent,
    this.onRemoveItem,
    this.swipeDeleteTrigger = AgileSwipeDeleteTrigger.handleOnly,
    this.swipeDeleteVisual = AgileSwipeDeleteVisual.openingTrashBadge,
    this.deleteThresholdPx = AgileSpringListPhysics.deleteThresholdPx,
    this.deleteHintLabel = '继续左滑',
    this.deleteArmedLabel = '松手删除',
    this.horizontalPadding = 14.0,
    this.topPadding = 4.0,
    this.bottomPadding = 110.0,
    this.itemHeight = AgileSpringListPhysics.itemHeight,
    this.itemGap = AgileSpringListPhysics.itemGap,
    this.borderRadius = 14.0,
    this.emptyBuilder,
  });

  final AgileSpringPhysicsListController? controller;
  final int itemCount;
  final String Function(int index) keyForIndex;
  final AgileSpringCardBuilder itemBuilder;
  final ValueChanged<int>? onEnsureIndexLoaded;
  final VoidCallback? onNearBottom;
  final ValueChanged<int>? onTapItem;
  final void Function(int fromIndex, int toIndex)? onReorderAdjacent;
  final ValueChanged<int>? onRemoveItem;
  final AgileSwipeDeleteTrigger swipeDeleteTrigger;
  final AgileSwipeDeleteVisual swipeDeleteVisual;
  final double deleteThresholdPx;
  final String deleteHintLabel;
  final String deleteArmedLabel;
  final double horizontalPadding;
  final double topPadding;
  final double bottomPadding;
  final double itemHeight;
  final double itemGap;
  final double borderRadius;
  final WidgetBuilder? emptyBuilder;

  @override
  State<AgileSpringPhysicsList> createState() => _AgileSpringPhysicsListState();
}

class _AgileSpringListHostScope extends InheritedWidget {
  const _AgileSpringListHostScope({
    required this.state,
    required super.child,
  });

  final _AgileSpringPhysicsListState state;

  static _AgileSpringPhysicsListState? maybeOf(BuildContext context) {
    return context
        .getInheritedWidgetOfExactType<_AgileSpringListHostScope>()
        ?.state;
  }

  @override
  bool updateShouldNotify(covariant _AgileSpringListHostScope oldWidget) =>
      oldWidget.state != state;
}

enum _CardGestureMode { none, scroll, swipe }

enum _HandleAxisMode { pending, verticalReorder, horizontalDelete }

class _CardPhysics {
  _CardPhysics({required double initialSlotY})
    : slotY = initialSlotY,
      targetSlotY = initialSlotY;

  double slotY;
  double vSlotY = 0.0;
  double targetSlotY;

  double springOffset = 0.0;
  double vOffset = 0.0;

  double x = 0.0;
  double vx = 0.0;
  double targetX = 0.0;

  /// Frozen trash-badge horizontal offset when a row is flying out on delete.
  double? frozenTrashTx;

  double scale = 1.0;
  double vScale = 0.0;
  double targetScale = 1.0;

  double opacity = 1.0;
  double targetOpacity = 1.0;
  bool removing = false;

  final ValueNotifier<double> deleteProgress = ValueNotifier<double>(0.0);

  void syncDeleteProgress(double thresholdPx) {
    final next = x < 0.0 ? (x.abs() / thresholdPx).clamp(0.0, 1.0) : 0.0;
    if ((deleteProgress.value - next).abs() > 0.002) {
      deleteProgress.value = next;
    }
  }

  void dispose() {
    deleteProgress.dispose();
  }
}

class _RemovingCardEntry {
  _RemovingCardEntry({
    required this.itemKey,
    required this.physics,
    required this.frozenCard,
  });

  final String itemKey;
  final _CardPhysics physics;
  final Widget frozenCard;
}

class _ActiveCardGesture {
  _ActiveCardGesture({
    required this.itemKey,
    required this.index,
    required this.pointerId,
    required this.startPos,
    required this.lastPos,
    required this.lastTimeUs,
  });

  final String itemKey;
  int index;
  final int pointerId;
  final Offset startPos;
  Offset lastPos;
  int lastTimeUs;
  double vx = 0.0;
  double vy = 0.0;
  _CardGestureMode mode = _CardGestureMode.none;
  bool armedHapticFired = false;
}

class _ActiveHandleGesture {
  _ActiveHandleGesture({
    required this.itemKey,
    required this.currentIndex,
    required this.pointerId,
    required this.startPos,
    required this.lastPos,
    required this.itemStartVisualY,
    required this.lastVisualY,
    required this.lastTimeUs,
  });

  final String itemKey;
  int currentIndex;
  final int pointerId;
  final Offset startPos;
  Offset lastPos;
  final double itemStartVisualY;
  double lastVisualY;
  int lastTimeUs;
  double vx = 0.0;
  double vy = 0.0;
  _HandleAxisMode axis = _HandleAxisMode.pending;
  bool armedHapticFired = false;
}

class _AgileSpringPhysicsListState extends State<AgileSpringPhysicsList>
    with SingleTickerProviderStateMixin {
  late final Ticker _ticker;
  final ValueNotifier<int> _frameTick = ValueNotifier<int>(0);
  final GlobalKey _viewportKey = GlobalKey();
  Duration _lastTick = Duration.zero;

  // Viewport geometry
  double _viewportH = 600.0;
  double _viewportW = 380.0;

  // Scroll physics state (exact HTML model)
  double _scrollY = 0.0;
  double _prevScrollY = 0.0;
  double _scrollVy = 0.0;
  double? _programmaticTargetScrollY;
  String? _anchorKey;
  int _anchorFallbackIdx = 0;
  bool _isScrollDragging = false;

  // Scrollbar indicator visibility
  bool _indicatorVisible = false;
  Timer? _indicatorHideTimer;

  // Per-item continuous dual-channel physics keyed by stable bijective `itemKey`
  final Map<String, _CardPhysics> _physics = <String, _CardPhysics>{};
  final List<_RemovingCardEntry> _removing = <_RemovingCardEntry>[];

  // Active pointers
  _ActiveCardGesture? _cardGesture;
  _ActiveHandleGesture? _handleGesture;
  // Prevents row-body pointer-down from ALSO firing when user pressed right 2-dot handle
  int? _handleClaimedPointerId;
  // Tracks trailing action button taps (`ⓘ` / `⋯`) so tap fires action, drag still scrolls!
  int? _actionTargetPointerId;
  VoidCallback? _actionTargetCallback;
  bool _nearBottomDispatched = false;

  // Cached virtual window to avoid unnecessary `setState` on every 60Hz frame
  int _renderedFirst = 0;
  int _renderedLast = -1;

  double get _stride => widget.itemHeight + widget.itemGap;

  double get _contentHeight {
    if (widget.itemCount <= 0) return 0.0;
    return widget.topPadding +
        widget.itemCount * _stride -
        widget.itemGap +
        widget.bottomPadding;
  }

  double get _maxScroll => math.max(0.0, _contentHeight - _viewportH);

  bool get _isActivelyReordering =>
      _handleGesture != null &&
      _handleGesture!.axis == _HandleAxisMode.verticalReorder;

  @override
  void initState() {
    super.initState();
    widget.controller?._attach(this);
    _ticker = createTicker(_onTick);
  }

  @override
  void didUpdateWidget(covariant AgileSpringPhysicsList oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller?._detach(this);
      widget.controller?._attach(this);
    }
    if (widget.itemCount == 0) {
      _scrollY = 0.0;
      _prevScrollY = 0.0;
      _scrollVy = 0.0;
      _programmaticTargetScrollY = null;
      _cardGesture = null;
      _handleGesture = null;
      for (final p in _physics.values) {
        p.dispose();
      }
      _physics.clear();
    } else {
      final maxS = _maxScroll;
      if (_scrollY > maxS && !_isScrollDragging && !_isActivelyReordering) {
        _ensureRunning();
      }
      _syncVisibleTargetsAndWake();
    }
  }

  @override
  void dispose() {
    widget.controller?._detach(this);
    _indicatorHideTimer?.cancel();
    _ticker.dispose();
    _frameTick.dispose();
    for (final p in _physics.values) {
      p.dispose();
    }
    for (final r in _removing) {
      r.physics.dispose();
    }
    super.dispose();
  }

  void _ensureRunning() {
    if (!_ticker.isActive) {
      _lastTick = Duration.zero;
      _ticker.start();
    }
  }

  void _flashScrollIndicator() {
    if (!_indicatorVisible && _maxScroll > 0.0) {
      setState(() => _indicatorVisible = true);
    }
    _indicatorHideTimer?.cancel();
    _indicatorHideTimer = Timer(const Duration(milliseconds: 700), () {
      if (mounted && _indicatorVisible) {
        setState(() => _indicatorVisible = false);
      }
    });
  }

  void _animateScrollToIndex(int index) {
    if (widget.itemCount <= 0) return;
    final clamped = index.clamp(0, widget.itemCount - 1);
    final desired = (widget.topPadding + clamped * _stride - _viewportH * 0.32)
        .clamp(0.0, _maxScroll);
    _scrollVy = 0.0;
    _programmaticTargetScrollY = desired;
    _anchorKey = widget.keyForIndex(clamped);
    _anchorFallbackIdx = clamped;
    _flashScrollIndicator();
    _ensureRunning();
  }

  (int, int) _computeVisibleRange() {
    if (widget.itemCount <= 0) return (0, -1);
    final rawFirst = ((_scrollY - widget.topPadding) / _stride).floor() - 3;
    final rawLast =
        ((_scrollY + _viewportH - widget.topPadding) / _stride).ceil() + 3;
    final first = rawFirst.clamp(0, widget.itemCount - 1);
    final last = rawLast.clamp(0, widget.itemCount - 1);
    return (first, last);
  }

  _CardPhysics _ensurePhysics(String key, int index) {
    final targetY = index * _stride;
    final existing = _physics[key];
    if (existing != null) {
      existing.targetSlotY = targetY;
      return existing;
    }
    final created = _CardPhysics(initialSlotY: targetY);
    _physics[key] = created;
    return created;
  }

  void _syncVisibleTargetsAndWake() {
    if (widget.itemCount <= 0) return;
    final (first, last) = _computeVisibleRange();
    bool needTick = false;
    for (int i = first; i <= last; i++) {
      final k = widget.keyForIndex(i);
      final targetY = i * _stride;
      final phys = _physics[k];
      if (phys != null) {
        if ((phys.targetSlotY - targetY).abs() > 0.1) {
          phys.targetSlotY = targetY;
          needTick = true;
        }
      }
    }
    if (needTick) {
      _ensureRunning();
    }
  }

  int _resolveCurrentIndex(String itemKey, int fallbackIndex) {
    if (widget.itemCount <= 0) return -1;
    final clamped = fallbackIndex.clamp(0, widget.itemCount - 1);
    if (widget.keyForIndex(clamped) == itemKey) return clamped;
    final (first, last) = _computeVisibleRange();
    for (int i = first; i <= last; i++) {
      if (widget.keyForIndex(i) == itemKey) return i;
    }
    return clamped;
  }

  /// Maps raw horizontal swipe distance (`x <= 0`) to circular trash badge translation
  /// so it slides 1:1 into the revealed right pocket and gently resists past `-68px`.
  static double _computeTrashTx(double x) {
    if (x >= 0.0) return 0.0;
    if (x >= -68.0) return x;
    return -68.0 + (x + 68.0) * 0.30;
  }

  // -------------------------------------------------------------------------
  // Pointer Entry Points:
  //   1. Right 2-dot handle (`_beginHandleGesture`) -> dual-axis reorder / delete
  //   2. Row body (`_beginCardGesture`) -> cohesive spring scroll & tap (or card-body swipe)
  //   3. Empty gap (`_beginEmptySpaceScroll`) -> cohesive spring scroll
  // -------------------------------------------------------------------------

  void _markActionTargetTap(int pointerId, VoidCallback onTap) {
    _actionTargetPointerId = pointerId;
    _actionTargetCallback = onTap;
  }

  void _beginHandleGesture(String itemKey, int index, PointerDownEvent e) {
    if (_handleGesture != null) return;
    final canReorder = widget.onReorderAdjacent != null;
    final canHandleDelete =
        widget.swipeDeleteTrigger == AgileSwipeDeleteTrigger.handleOnly &&
        widget.onRemoveItem != null;
    if (!canReorder && !canHandleDelete) return;

    _handleClaimedPointerId = e.pointer;
    _cardGesture = null;
    _programmaticTargetScrollY = null;
    _scrollVy = 0.0;
    _isScrollDragging = false;
    _anchorKey = itemKey;
    _anchorFallbackIdx = index;

    final phys = _ensurePhysics(itemKey, index);
    if (phys.removing) return;

    final startVisualY = phys.slotY - _scrollY;
    _handleGesture = _ActiveHandleGesture(
      itemKey: itemKey,
      currentIndex: index,
      pointerId: e.pointer,
      startPos: e.position,
      lastPos: e.position,
      itemStartVisualY: startVisualY,
      lastVisualY: startVisualY,
      lastTimeUs: e.timeStamp.inMicroseconds,
    );

    // If handle only supports reorder (no horizontal delete), lift immediately!
    if (canReorder && !canHandleDelete) {
      _lockHandleToVerticalReorder(_handleGesture!, phys);
    }
  }

  void _lockHandleToVerticalReorder(
    _ActiveHandleGesture hg,
    _CardPhysics phys,
  ) {
    hg.axis = _HandleAxisMode.verticalReorder;
    phys.targetScale = AgileSpringListPhysics.reorderLiftScale;
    phys.targetX = 0.0;
    phys.x = 0.0;
    phys.springOffset = 0.0;
    phys.vOffset = 0.0;
    phys.syncDeleteProgress(widget.deleteThresholdPx);
    WindChimeHaptics.tap();
    setState(() {});
    _ensureRunning();
  }

  void _beginCardGesture(String itemKey, int index, PointerDownEvent e) {
    if (_handleClaimedPointerId == e.pointer) return;
    if (_handleGesture != null || _cardGesture != null) return;

    final phys = _ensurePhysics(itemKey, index);
    if (phys.removing) return;

    _programmaticTargetScrollY = null;
    _scrollVy = 0.0;
    _anchorKey = itemKey;
    _anchorFallbackIdx = index;

    _cardGesture = _ActiveCardGesture(
      itemKey: itemKey,
      index: index,
      pointerId: e.pointer,
      startPos: e.position,
      lastPos: e.position,
      lastTimeUs: e.timeStamp.inMicroseconds,
    );
  }

  void _beginEmptySpaceScroll(PointerDownEvent e) {
    if (_handleClaimedPointerId == e.pointer ||
        _handleGesture != null ||
        _cardGesture != null ||
        widget.itemCount <= 0) {
      return;
    }
    final localY = e.localPosition.dy;
    final approxIdx = ((localY + _scrollY - widget.topPadding) / _stride)
        .floor()
        .clamp(0, widget.itemCount - 1);
    final k = widget.keyForIndex(approxIdx);
    _programmaticTargetScrollY = null;
    _scrollVy = 0.0;
    _anchorKey = k;
    _anchorFallbackIdx = approxIdx;

    _cardGesture = _ActiveCardGesture(
      itemKey: k,
      index: approxIdx,
      pointerId: e.pointer,
      startPos: e.position,
      lastPos: e.position,
      lastTimeUs: e.timeStamp.inMicroseconds,
    )..mode = _CardGestureMode.scroll;
    _isScrollDragging = true;
    _ensureRunning();
  }

  void _onViewportPointerMove(PointerMoveEvent e) {
    // 1. Handle dual-axis gesture (Fluid 2-dot `:` handle: vertical reorder OR left-swipe delete)
    final hg = _handleGesture;
    if (hg != null && e.pointer == hg.pointerId) {
      final totalDx = e.position.dx - hg.startPos.dx;
      final totalDy = e.position.dy - hg.startPos.dy;
      final stepDx = e.position.dx - hg.lastPos.dx;
      final nowUs = e.timeStamp.inMicroseconds;
      final dt = math.max((nowUs - hg.lastTimeUs) / 1e6, 0.004);
      final phys = _physics[hg.itemKey];
      if (phys == null || phys.removing) return;

      if (hg.axis == _HandleAxisMode.pending) {
        if (math.sqrt(totalDx * totalDx + totalDy * totalDy) <
            AgileSpringListPhysics.handleAxisLockDeadzonePx) {
          return;
        }
        final bool canHandleDelete =
            widget.swipeDeleteTrigger == AgileSwipeDeleteTrigger.handleOnly &&
            widget.onRemoveItem != null;
        final bool canReorder = widget.onReorderAdjacent != null;
        final bool preferHorizLeft =
            canHandleDelete &&
            totalDx < 0.0 &&
            totalDx.abs() >
                totalDy.abs() * AgileSpringListPhysics.horizontalLockRatio;
        if (preferHorizLeft) {
          hg.axis = _HandleAxisMode.horizontalDelete;
          setState(() {}); // Raise swiping row z-order cleanly
        } else if (canReorder) {
          _lockHandleToVerticalReorder(hg, phys);
        } else if (canHandleDelete) {
          hg.axis = _HandleAxisMode.horizontalDelete;
          setState(() {});
        }
      }

      if (hg.axis == _HandleAxisMode.verticalReorder) {
        hg.lastPos = e.position;
        _updateReorderPosition(nowUs: nowUs);
        _ensureRunning();
      } else if (hg.axis == _HandleAxisMode.horizontalDelete) {
        phys.x = totalDx < 0.0 ? totalDx : totalDx * 0.14;
        phys.syncDeleteProgress(widget.deleteThresholdPx);
        hg.vx = hg.vx * 0.5 + (stepDx / dt) * 0.5;
        final armed = phys.x <= -widget.deleteThresholdPx;
        if (armed != hg.armedHapticFired) {
          hg.armedHapticFired = armed;
          WindChimeHaptics.heavy();
        }
        hg.lastPos = e.position;
        hg.lastTimeUs = nowUs;
        _frameTick.value = _frameTick.value + 1;
      }
      return;
    }

    // 2. Row body gesture (cohesive spring scroll, plus optional card-body swipe if configured)
    final g = _cardGesture;
    if (g == null || e.pointer != g.pointerId) return;

    final totalDx = e.position.dx - g.startPos.dx;
    final totalDy = e.position.dy - g.startPos.dy;
    final stepDx = e.position.dx - g.lastPos.dx;
    final stepDy = e.position.dy - g.lastPos.dy;
    final nowUs = e.timeStamp.inMicroseconds;
    final dt = math.max((nowUs - g.lastTimeUs) / 1e6, 0.004);

    if (g.mode == _CardGestureMode.none) {
      if (math.sqrt(totalDx * totalDx + totalDy * totalDy) < 5.0) return;
      final bool allowBodySwipe =
          widget.swipeDeleteTrigger == AgileSwipeDeleteTrigger.cardBody &&
          widget.onRemoveItem != null;
      if (allowBodySwipe &&
          totalDx.abs() >
              totalDy.abs() * AgileSpringListPhysics.horizontalLockRatio) {
        g.mode = _CardGestureMode.swipe;
        setState(() {});
      } else {
        g.mode = _CardGestureMode.scroll;
        _isScrollDragging = true;
        _anchorKey = g.itemKey;
        _anchorFallbackIdx = g.index;
        _flashScrollIndicator();
      }
    }

    if (g.mode == _CardGestureMode.scroll) {
      final maxS = _maxScroll;
      double deltaScroll = -stepDy;
      if ((_scrollY < 0.0 && deltaScroll < 0.0) ||
          (_scrollY > maxS && deltaScroll > 0.0)) {
        deltaScroll *= AgileSpringListPhysics.overscrollResistance;
      }
      _scrollY += deltaScroll;
      g.vy = g.vy * 0.55 + (deltaScroll / dt) * 0.45;
      _flashScrollIndicator();
      _checkWindowShift();
      _ensureRunning();
    } else if (g.mode == _CardGestureMode.swipe) {
      final phys = _physics[g.itemKey];
      if (phys != null && !phys.removing) {
        phys.x = totalDx < 0.0 ? totalDx : totalDx * 0.18;
        phys.syncDeleteProgress(widget.deleteThresholdPx);
        g.vx = g.vx * 0.5 + (stepDx / dt) * 0.5;
        final armed = phys.x <= -widget.deleteThresholdPx;
        if (armed != g.armedHapticFired) {
          g.armedHapticFired = armed;
          WindChimeHaptics.heavy();
        }
        _frameTick.value = _frameTick.value + 1;
      }
    }

    g.lastPos = e.position;
    g.lastTimeUs = nowUs;
  }

  void _onViewportPointerUp(PointerUpEvent e) {
    if (_handleClaimedPointerId == e.pointer) {
      _handleClaimedPointerId = null;
    }

    final hg = _handleGesture;
    if (hg != null && e.pointer == hg.pointerId) {
      _finishHandleGesture(isCancel: false);
      return;
    }

    final g = _cardGesture;
    if (g == null || e.pointer != g.pointerId) return;

    final mode = g.mode;
    final releaseVx = g.vx;
    final staleMs = (e.timeStamp.inMicroseconds - g.lastTimeUs) / 1000.0;
    final releaseVy = staleMs > 70.0 ? 0.0 : g.vy;
    final itemKey = g.itemKey;
    final idx = _resolveCurrentIndex(itemKey, g.index);
    _cardGesture = null;

    if (mode == _CardGestureMode.none) {
      if (_actionTargetPointerId == e.pointer && _actionTargetCallback != null) {
        final cb = _actionTargetCallback!;
        _actionTargetPointerId = null;
        _actionTargetCallback = null;
        cb();
        return;
      }
      if (idx >= 0) {
        widget.onTapItem?.call(idx);
      }
      return;
    }

    if (_actionTargetPointerId == e.pointer) {
      _actionTargetPointerId = null;
      _actionTargetCallback = null;
    }

    if (mode == _CardGestureMode.scroll) {
      _isScrollDragging = false;
      _scrollVy = releaseVy.clamp(-2400.0, 2400.0);
      _ensureRunning();
      return;
    }

    if (mode == _CardGestureMode.swipe) {
      _resolveSwipeRelease(itemKey, idx, releaseVx, isCancel: false);
    }
  }

  void _onViewportPointerCancel(PointerCancelEvent e) {
    if (_handleClaimedPointerId == e.pointer) {
      _handleClaimedPointerId = null;
    }
    if (_actionTargetPointerId == e.pointer) {
      _actionTargetPointerId = null;
      _actionTargetCallback = null;
    }
    if (_handleGesture != null && e.pointer == _handleGesture!.pointerId) {
      _finishHandleGesture(isCancel: true);
      return;
    }
    final g = _cardGesture;
    if (g == null || e.pointer != g.pointerId) return;
    final mode = g.mode;
    final itemKey = g.itemKey;
    _cardGesture = null;
    _isScrollDragging = false;
    if (mode == _CardGestureMode.swipe) {
      _resolveSwipeRelease(itemKey, g.index, 0.0, isCancel: true);
    }
    _ensureRunning();
  }

  void _finishHandleGesture({required bool isCancel}) {
    final hg = _handleGesture;
    if (hg == null) return;
    final axis = hg.axis;
    final itemKey = hg.itemKey;
    final idx = _resolveCurrentIndex(itemKey, hg.currentIndex);
    final releaseVx = hg.vx;
    final releaseVy = hg.vy;
    _handleGesture = null;

    if (axis == _HandleAxisMode.verticalReorder) {
      final phys = _physics[itemKey];
      if (phys != null) {
        phys.targetScale = 1.0;
        phys.targetSlotY = (idx >= 0 ? idx : hg.currentIndex) * _stride;
        phys.vSlotY =
            (releaseVy * AgileSpringListPhysics.releaseVelocityInheritance)
                .clamp(-1400.0, 1400.0);
      }
      setState(() {});
      _ensureRunning();
      return;
    }

    if (axis == _HandleAxisMode.horizontalDelete) {
      _resolveSwipeRelease(itemKey, idx, releaseVx, isCancel: isCancel);
      return;
    }
  }

  void _resolveSwipeRelease(
    String itemKey,
    int idx,
    double releaseVx, {
    required bool isCancel,
  }) {
    final phys = _physics[itemKey];
    if (phys == null || phys.removing) {
      setState(() {});
      return;
    }
    if (!isCancel && idx >= 0) {
      final bool overThreshold = phys.x <= -widget.deleteThresholdPx;
      final bool fastFling =
          phys.x < AgileSpringListPhysics.fastFlingMinX &&
          releaseVx < AgileSpringListPhysics.fastFlingMinVx;
      if (overThreshold || fastFling) {
        _triggerDelete(itemKey, idx, releaseVx);
        return;
      }
    }
    phys.targetX = 0.0;
    phys.vx = isCancel ? 0.0 : (releaseVx * 0.4).clamp(-900.0, 900.0);
    setState(() {});
    _ensureRunning();
  }

  void _onPointerSignal(PointerSignalEvent e) {
    if (e is! PointerScrollEvent ||
        widget.itemCount <= 0 ||
        _isActivelyReordering) {
      return;
    }
    _programmaticTargetScrollY = null;
    final localY = e.localPosition.dy - widget.topPadding;
    final hoveredIdx = ((localY + _scrollY) / _stride).floor().clamp(
      0,
      widget.itemCount - 1,
    );
    _anchorKey = widget.keyForIndex(hoveredIdx);
    _anchorFallbackIdx = hoveredIdx;
    final maxS = _maxScroll;
    double delta = e.scrollDelta.dy * 0.8;
    if ((_scrollY < 0.0 && delta < 0.0) || (_scrollY > maxS && delta > 0.0)) {
      delta *= 0.25;
    }
    _scrollY += delta;
    _scrollVy = (delta * 10.0).clamp(-1600.0, 1600.0);
    _flashScrollIndicator();
    _checkWindowShift();
    _ensureRunning();
  }

  void _updateReorderPosition({required int nowUs}) {
    final hg = _handleGesture;
    if (hg == null ||
        hg.axis != _HandleAxisMode.verticalReorder ||
        widget.itemCount <= 0) {
      return;
    }
    final phys = _physics[hg.itemKey];
    if (phys == null) return;

    final rawVisualY =
        hg.itemStartVisualY + (hg.lastPos.dy - hg.startPos.dy);
    final dt = math.max((nowUs - hg.lastTimeUs) / 1e6, 0.004);
    hg.vy = (rawVisualY - hg.lastVisualY) / dt;
    hg.lastVisualY = rawVisualY;
    hg.lastTimeUs = nowUs;

    phys.slotY = rawVisualY + _scrollY;
    final desiredIdx = (phys.slotY / _stride).round().clamp(
      0,
      widget.itemCount - 1,
    );
    if (desiredIdx != hg.currentIndex) {
      int cur = hg.currentIndex;
      final step = desiredIdx > cur ? 1 : -1;
      while (cur != desiredIdx) {
        final next = cur + step;
        final neighborKey = widget.keyForIndex(next);
        final neighborPhys = _ensurePhysics(neighborKey, next);
        neighborPhys.targetSlotY = cur * _stride;
        phys.targetSlotY = next * _stride;

        widget.onReorderAdjacent?.call(cur, next);
        cur = next;
      }
      hg.currentIndex = cur;
      _anchorFallbackIdx = cur;
      WindChimeHaptics.tick();
      _ensureRunning();
    }
    _frameTick.value = _frameTick.value + 1;
  }

  void _triggerDelete(String itemKey, int index, double releaseVx) {
    final phys = _physics.remove(itemKey);
    if (phys == null) {
      widget.onRemoveItem?.call(index);
      return;
    }

    phys.deleteProgress.value = 1.0;
    final frozen = widget.itemBuilder(
      context,
      index,
      itemKey,
      false,
      true,
      phys.deleteProgress,
    );
    phys.removing = true;
    phys.frozenTrashTx = _computeTrashTx(phys.x);
    phys.targetX = -(_viewportW + 80.0);
    phys.vx = math.min(releaseVx, -700.0);
    phys.targetOpacity = 0.0;
    phys.targetScale = 0.94;
    _removing.add(
      _RemovingCardEntry(itemKey: itemKey, physics: phys, frozenCard: frozen),
    );

    if (_anchorKey == itemKey) {
      if (widget.itemCount > 1) {
        final fallback = math.min(index + 1, widget.itemCount - 1);
        _anchorKey = widget.keyForIndex(fallback);
        _anchorFallbackIdx = math.min(index, widget.itemCount - 2);
      } else {
        _anchorKey = null;
        _anchorFallbackIdx = 0;
      }
    }

    // Exact HTML upward spring reconnection kick for visible items below the deleted row!
    final (_, lastVis) = _computeVisibleRange();
    final kickEnd = math.min(widget.itemCount - 1, lastVis + 4);
    for (int i = index + 1; i <= kickEnd; i++) {
      final k = widget.keyForIndex(i);
      final p = _ensurePhysics(k, i);
      p.targetSlotY = (i - 1) * _stride;
      p.vSlotY -= 80.0 * math.max(0.35, 1.0 - (i - (index + 1)) * 0.14);
    }

    WindChimeHaptics.impact();
    widget.onRemoveItem?.call(index);
    setState(() {});
    _ensureRunning();
  }

  void _checkWindowShift() {
    final (first, last) = _computeVisibleRange();
    if (first != _renderedFirst || last != _renderedLast) {
      setState(() {
        _renderedFirst = first;
        _renderedLast = last;
      });
    }
  }

  // -------------------------------------------------------------------------
  // Core 60/120Hz Physics Simulation Tick (Exact Finalized HTML Equations!)
  // -------------------------------------------------------------------------

  void _onTick(Duration elapsed) {
    final double dt = _lastTick == Duration.zero
        ? (1.0 / 60.0)
        : ((elapsed - _lastTick).inMicroseconds / 1e6).clamp(
            0.001,
            AgileSpringListPhysics.maxDtSec,
          );
    _lastTick = elapsed;

    final maxS = _maxScroll;
    bool scrollActive = false;

    // 1. Update scrollY: reorder edge auto-scroll | programmatic locate | inertia / boundary spring
    final hg = _handleGesture;
    final bool reorderingActive =
        hg != null && hg.axis == _HandleAxisMode.verticalReorder;
    if (reorderingActive) {
      scrollActive = true;
      final box = _viewportKey.currentContext?.findRenderObject() as RenderBox?;
      if (box != null && box.hasSize) {
        final topGlobal = box.localToGlobal(Offset.zero).dy;
        final bottomGlobal = topGlobal + box.size.height;
        const edgeZone = AgileSpringListPhysics.autoScrollEdgePx;
        double scrollSpeed = 0.0;
        if (hg.lastPos.dy < topGlobal + edgeZone) {
          final ratio =
              1.0 - ((hg.lastPos.dy - topGlobal) / edgeZone).clamp(0.0, 1.0);
          scrollSpeed = -AgileSpringListPhysics.autoScrollMaxSpeed * ratio;
        } else if (hg.lastPos.dy > bottomGlobal - edgeZone) {
          final ratio =
              1.0 -
              ((bottomGlobal - hg.lastPos.dy) / edgeZone).clamp(0.0, 1.0);
          scrollSpeed = AgileSpringListPhysics.autoScrollMaxSpeed * ratio;
        }
        if (scrollSpeed != 0.0) {
          _scrollY = (_scrollY + scrollSpeed * dt).clamp(0.0, maxS);
          _updateReorderPosition(nowUs: elapsed.inMicroseconds);
          _flashScrollIndicator();
        }
      }
    } else if (_programmaticTargetScrollY != null) {
      final target = _programmaticTargetScrollY!.clamp(0.0, maxS);
      final diff = _scrollY - target;
      _scrollVy += (-170.0 * diff - 23.0 * _scrollVy) * dt;
      _scrollY += _scrollVy * dt;
      if (diff.abs() < 0.35 && _scrollVy.abs() < 2.0) {
        _scrollY = target;
        _scrollVy = 0.0;
        _programmaticTargetScrollY = null;
      } else {
        scrollActive = true;
      }
    } else if (!_isScrollDragging) {
      if (_scrollY < 0.0) {
        _scrollVy +=
            (-AgileSpringListPhysics.boundaryStiffness * _scrollY -
                AgileSpringListPhysics.boundaryDamping * _scrollVy) *
            dt;
        _scrollY += _scrollVy * dt;
        if (_scrollY.abs() < 0.2 && _scrollVy.abs() < 1.0) {
          _scrollY = 0.0;
          _scrollVy = 0.0;
        } else {
          scrollActive = true;
        }
      } else if (_scrollY > maxS) {
        final over = _scrollY - maxS;
        _scrollVy +=
            (-AgileSpringListPhysics.boundaryStiffness * over -
                AgileSpringListPhysics.boundaryDamping * _scrollVy) *
            dt;
        _scrollY += _scrollVy * dt;
        if (over.abs() < 0.2 && _scrollVy.abs() < 1.0) {
          _scrollY = maxS;
          _scrollVy = 0.0;
        } else {
          scrollActive = true;
        }
      } else if (_scrollVy.abs() > 0.5) {
        _scrollVy *= math.exp(-AgileSpringListPhysics.scrollFrictionDecay * dt);
        _scrollY += _scrollVy * dt;
        if (_scrollVy.abs() < 1.5) {
          _scrollVy = 0.0;
        } else {
          scrollActive = true;
          _flashScrollIndicator();
        }
      }
    } else {
      scrollActive = true;
    }

    final frameDeltaScroll = _scrollY - _prevScrollY;
    _prevScrollY = _scrollY;

    // 2. Step dual-channel springs (`slotY` + `springOffset`) on virtualized active window
    const k = AgileSpringListPhysics.stiffness;
    const c = AgileSpringListPhysics.damping;
    const m = AgileSpringListPhysics.mass;
    const substeps = AgileSpringListPhysics.substeps;
    final subDt = dt / substeps;

    final (first, last) = _computeVisibleRange();
    final activeKeys = <String>{};
    bool anyCardActive = false;

    if (widget.itemCount > 0) {
      int anchorIdx = _anchorFallbackIdx.clamp(0, widget.itemCount - 1);
      if (_anchorKey != null) {
        for (int i = first; i <= last; i++) {
          if (widget.keyForIndex(i) == _anchorKey) {
            anchorIdx = i;
            _anchorFallbackIdx = i;
            break;
          }
        }
      }

      for (int i = first; i <= last; i++) {
        final itemKey = widget.keyForIndex(i);
        activeKeys.add(itemKey);
        final item = _ensurePhysics(itemKey, i);
        final bool isReordering = reorderingActive && hg.itemKey == itemKey;
        final bool isSwiping =
            (hg != null &&
                hg.itemKey == itemKey &&
                hg.axis == _HandleAxisMode.horizontalDelete) ||
            (_cardGesture != null &&
                _cardGesture!.itemKey == itemKey &&
                _cardGesture!.mode == _CardGestureMode.swipe);

        // Channel 1: Layout slotY spring
        if (!isReordering) {
          for (int s = 0; s < substeps; s++) {
            item.vSlotY +=
                ((-k * 1.15 * (item.slotY - item.targetSlotY) -
                        c * 1.05 * item.vSlotY) /
                    m) *
                subDt;
            item.slotY += item.vSlotY * subDt;
          }
          if ((item.slotY - item.targetSlotY).abs() < 0.06 &&
              item.vSlotY.abs() < 0.06) {
            item.slotY = item.targetSlotY;
            item.vSlotY = 0.0;
          } else {
            anyCardActive = true;
          }
        }

        // Channel 2: Anchor-based scroll lag springOffset
        if (!reorderingActive && frameDeltaScroll.abs() > 0.001) {
          final dist = (i - anchorIdx).abs();
          if (dist > 0) {
            final resistance = math.min(
              AgileSpringListPhysics.maxResistance,
              dist * AgileSpringListPhysics.lagPerItem,
            );
            item.springOffset += frameDeltaScroll * resistance;
          }
        }
        if (item.springOffset.abs() > AgileSpringListPhysics.maxOffset) {
          item.springOffset =
              item.springOffset.sign * AgileSpringListPhysics.maxOffset;
        }
        for (int s = 0; s < substeps; s++) {
          item.vOffset +=
              ((-k * item.springOffset - c * item.vOffset) / m) * subDt;
          item.springOffset += item.vOffset * subDt;
        }
        if (item.springOffset.abs() < 0.04 && item.vOffset.abs() < 0.04) {
          item.springOffset = 0.0;
          item.vOffset = 0.0;
        } else {
          anyCardActive = true;
        }

        // Channel 3: Horizontal swipe return spring
        if (!isSwiping) {
          item.vx +=
              ((-(k * 1.15) * (item.x - item.targetX) -
                      (c * 1.1) * item.vx) /
                  m) *
              dt;
          item.x += item.vx * dt;
          if ((item.x - item.targetX).abs() < 0.08 && item.vx.abs() < 0.08) {
            item.x = item.targetX;
            item.vx = 0.0;
          } else {
            anyCardActive = true;
          }
          item.syncDeleteProgress(widget.deleteThresholdPx);
        } else {
          anyCardActive = true;
        }

        // Channel 4: Lift scale & opacity springs
        item.vScale += (-380.0 * (item.scale - item.targetScale) -
                26.0 * item.vScale) *
            dt;
        item.scale += item.vScale * dt;
        if ((item.scale - item.targetScale).abs() < 0.0008 &&
            item.vScale.abs() < 0.008) {
          item.scale = item.targetScale;
          item.vScale = 0.0;
        } else {
          anyCardActive = true;
        }
        item.opacity +=
            (item.targetOpacity - item.opacity) * math.min(1.0, dt * 14.0);
        if ((item.opacity - item.targetOpacity).abs() > 0.005) {
          anyCardActive = true;
        } else {
          item.opacity = item.targetOpacity;
        }
      }
    }

    // Prune off-screen settled physics nodes so memory remains O(viewport)
    if (_physics.length > activeKeys.length + 12) {
      final stale = <String>[];
      _physics.forEach((key, p) {
        if (activeKeys.contains(key)) return;
        if (hg != null && hg.itemKey == key) return;
        if (_cardGesture != null && _cardGesture!.itemKey == key) return;
        stale.add(key);
      });
      for (final key in stale) {
        _physics.remove(key)?.dispose();
      }
    }

    // 3. Step deleting fly-out rows
    bool removedAny = false;
    for (int i = _removing.length - 1; i >= 0; i--) {
      final entry = _removing[i];
      final p = entry.physics;
      p.vx += (-220.0 * (p.x - p.targetX) - 24.0 * p.vx) * dt;
      p.x += p.vx * dt;
      p.opacity += (0.0 - p.opacity) * math.min(1.0, dt * 12.0);
      p.vScale += (-380.0 * (p.scale - p.targetScale) - 26.0 * p.vScale) * dt;
      p.scale += p.vScale * dt;
      if (p.opacity < 0.02 || p.x < p.targetX + 20.0) {
        final removed = _removing.removeAt(i);
        removed.physics.dispose();
        removedAny = true;
      } else {
        anyCardActive = true;
      }
    }

    if (removedAny || first != _renderedFirst || last != _renderedLast) {
      setState(() {
        _renderedFirst = first;
        _renderedLast = last;
      });
    }

    _frameTick.value = _frameTick.value + 1;

    if (!scrollActive &&
        !anyCardActive &&
        _removing.isEmpty &&
        _cardGesture == null &&
        _handleGesture == null) {
      _ticker.stop();
    }
  }

  Widget _buildPositionedCard({
    required int index,
    required String itemKey,
    required _CardPhysics phys,
    required bool isDragging,
    required bool isSwiping,
  }) {
    final cardContent = widget.itemBuilder(
      context,
      index,
      itemKey,
      isDragging,
      isSwiping,
      phys.deleteProgress,
    );
    final bool canSwipeDelete =
        widget.swipeDeleteTrigger != AgileSwipeDeleteTrigger.disabled &&
        widget.onRemoveItem != null;
    return Positioned.fill(
      key: ValueKey<String>('sl_card_$itemKey'),
      left: widget.horizontalPadding,
      right: widget.horizontalPadding,
      child: _SpringCardLayer(
        frameTick: _frameTick,
        physics: phys,
        topPadding: widget.topPadding,
        itemHeight: widget.itemHeight,
        borderRadius: widget.borderRadius,
        deleteThresholdPx: widget.deleteThresholdPx,
        scrollYGetter: () => _scrollY,
        enableSwipeVisual: canSwipeDelete,
        swipeDeleteVisual: widget.swipeDeleteVisual,
        deleteHintLabel: widget.deleteHintLabel,
        deleteArmedLabel: widget.deleteArmedLabel,
        onCardPointerDown: (e) => _beginCardGesture(itemKey, index, e),
        child: cardContent,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (widget.itemCount <= 0 && _removing.isEmpty) {
      return widget.emptyBuilder?.call(context) ?? const SizedBox.shrink();
    }

    return _AgileSpringListHostScope(
      state: this,
      child: LayoutBuilder(
        builder: (context, constraints) {
          _viewportW = constraints.maxWidth.isFinite
              ? constraints.maxWidth
              : 380.0;
          _viewportH = constraints.maxHeight.isFinite
              ? constraints.maxHeight
              : 600.0;

          final (first, last) = _computeVisibleRange();
          _renderedFirst = first;
          _renderedLast = last;

          if (widget.onNearBottom != null && widget.itemCount > 0) {
            final bool nearEnd = last >= widget.itemCount - 16;
            if (nearEnd && !_nearBottomDispatched) {
              _nearBottomDispatched = true;
              WidgetsBinding.instance.addPostFrameCallback((_) {
                if (mounted) widget.onNearBottom?.call();
              });
            } else if (!nearEnd) {
              _nearBottomDispatched = false;
            }
          }

          final hg = _handleGesture;
          final normalLayers = <Widget>[];
          final elevatedLayers = <Widget>[];

          for (int i = first; i <= last; i++) {
            widget.onEnsureIndexLoaded?.call(i);
            final itemKey = widget.keyForIndex(i);
            final phys = _ensurePhysics(itemKey, i);
            final bool isDragging =
                hg != null &&
                hg.itemKey == itemKey &&
                hg.axis == _HandleAxisMode.verticalReorder;
            final bool isSwiping =
                (hg != null &&
                    hg.itemKey == itemKey &&
                    hg.axis == _HandleAxisMode.horizontalDelete) ||
                (_cardGesture != null &&
                    _cardGesture!.itemKey == itemKey &&
                    _cardGesture!.mode == _CardGestureMode.swipe);

            final layer = _buildPositionedCard(
              index: i,
              itemKey: itemKey,
              phys: phys,
              isDragging: isDragging,
              isSwiping: isSwiping,
            );
            if (isDragging || isSwiping) {
              elevatedLayers.add(layer);
            } else {
              normalLayers.add(layer);
            }
          }

          // Keep actively reordered row mounted on top even if auto-scrolled momentarily near edge
          if (hg != null &&
              hg.axis == _HandleAxisMode.verticalReorder &&
              (hg.currentIndex < first || hg.currentIndex > last) &&
              hg.currentIndex >= 0 &&
              hg.currentIndex < widget.itemCount) {
            final phys = _ensurePhysics(hg.itemKey, hg.currentIndex);
            elevatedLayers.add(
              _buildPositionedCard(
                index: hg.currentIndex,
                itemKey: hg.itemKey,
                phys: phys,
                isDragging: true,
                isSwiping: false,
              ),
            );
          }

          // Deleting rows flying out left (rendered BEHIND rising living rows!)
          final removingLayers = <Widget>[
            for (final rem in _removing)
              Positioned.fill(
                key: ValueKey<String>('sl_rem_${rem.itemKey}'),
                left: widget.horizontalPadding,
                right: widget.horizontalPadding,
                child: _SpringCardLayer(
                  frameTick: _frameTick,
                  physics: rem.physics,
                  topPadding: widget.topPadding,
                  itemHeight: widget.itemHeight,
                  borderRadius: widget.borderRadius,
                  deleteThresholdPx: widget.deleteThresholdPx,
                  scrollYGetter: () => _scrollY,
                  enableSwipeVisual: true,
                  swipeDeleteVisual: widget.swipeDeleteVisual,
                  deleteHintLabel: widget.deleteHintLabel,
                  deleteArmedLabel: widget.deleteArmedLabel,
                  onCardPointerDown: null,
                  child: rem.frozenCard,
                ),
              ),
          ];

          return Listener(
            key: _viewportKey,
            behavior: HitTestBehavior.opaque,
            onPointerDown: _beginEmptySpaceScroll,
            onPointerMove: _onViewportPointerMove,
            onPointerUp: _onViewportPointerUp,
            onPointerCancel: _onViewportPointerCancel,
            onPointerSignal: _onPointerSignal,
            child: ClipRect(
              child: Stack(
                fit: StackFit.expand,
                clipBehavior: Clip.hardEdge,
                children: [
                  ...removingLayers,
                  ...normalLayers,
                  ...elevatedLayers,
                  // Subtle fading right-edge scroll indicator matching HTML spec
                  Positioned(
                    top: 10,
                    bottom: 10,
                    right: 4,
                    width: 4,
                    child: IgnorePointer(
                      child: AnimatedOpacity(
                        opacity: (_indicatorVisible && _maxScroll > 0.0)
                            ? 1.0
                            : 0.0,
                        duration: const Duration(milliseconds: 220),
                        child: AnimatedBuilder(
                          animation: _frameTick,
                          builder: (context, _) {
                            final maxS = _maxScroll;
                            if (maxS <= 0.0) return const SizedBox.shrink();
                            final trackH = math.max(1.0, _viewportH - 20.0);
                            final contentH = math.max(1.0, _contentHeight);
                            final thumbH = math.max(
                              32.0,
                              (_viewportH / contentH) * trackH,
                            );
                            final progress = (_scrollY / maxS).clamp(0.0, 1.0);
                            final thumbTop = progress * (trackH - thumbH);
                            return Align(
                              alignment: Alignment.topCenter,
                              child: Transform.translate(
                                offset: Offset(0, thumbTop),
                                child: Container(
                                  width: 4,
                                  height: thumbH,
                                  decoration: BoxDecoration(
                                    color: Colors.white.withValues(alpha: 0.34),
                                    borderRadius: BorderRadius.circular(999),
                                  ),
                                ),
                              ),
                            );
                          },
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
    );
  }
}

/// GPU-accelerated per-row transform layer (`translate3d` + `scale` + `opacity` +
/// animated opening-lid circular trash badge or full-card backdrop) with zero layout reflows!
class _SpringCardLayer extends StatelessWidget {
  const _SpringCardLayer({
    required this.frameTick,
    required this.physics,
    required this.topPadding,
    required this.itemHeight,
    required this.borderRadius,
    required this.deleteThresholdPx,
    required this.scrollYGetter,
    required this.enableSwipeVisual,
    required this.swipeDeleteVisual,
    required this.deleteHintLabel,
    required this.deleteArmedLabel,
    required this.onCardPointerDown,
    required this.child,
  });

  final ValueNotifier<int> frameTick;
  final _CardPhysics physics;
  final double topPadding;
  final double itemHeight;
  final double borderRadius;
  final double deleteThresholdPx;
  final double Function() scrollYGetter;
  final bool enableSwipeVisual;
  final AgileSwipeDeleteVisual swipeDeleteVisual;
  final String deleteHintLabel;
  final String deleteArmedLabel;
  final ValueChanged<PointerDownEvent>? onCardPointerDown;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: frameTick,
      child: child,
      builder: (context, cardChild) {
        final double visualY =
            topPadding + physics.slotY - scrollYGetter() + physics.springOffset;
        final double x = physics.x;
        final double scale = physics.scale;
        final double opacity = physics.opacity.clamp(0.0, 1.0);
        final double deleteProgress = x < 0.0
            ? (x.abs() / deleteThresholdPx).clamp(0.0, 1.0)
            : 0.0;
        final bool armed = x <= -deleteThresholdPx;
        final bool showTrash = enableSwipeVisual &&
            swipeDeleteVisual == AgileSwipeDeleteVisual.openingTrashBadge &&
            (x < -2.0 || physics.removing);
        final bool showFullBackdrop = enableSwipeVisual &&
            swipeDeleteVisual == AgileSwipeDeleteVisual.fullCardBackdrop &&
            x < -4.0;

        final double trashTx =
            physics.frozenTrashTx ??
            _AgileSpringPhysicsListState._computeTrashTx(x);
        final double trashOpacity = physics.removing
            ? opacity
            : (x.abs() / 28.0).clamp(0.0, 1.0);

        // Full-viewport outer Transform ensures RenderBox.size.contains(pos) passes
        // hit-testing for EVERY row at any visualY (0..viewportH) with ZERO layout reflows!
        return Transform.translate(
          offset: Offset(0.0, visualY),
          child: Align(
            alignment: Alignment.topCenter,
            child: SizedBox(
              height: itemHeight,
              width: double.infinity,
              child: RepaintBoundary(
                child: Transform.scale(
                  scale: scale,
                  alignment: Alignment.center,
                  child: Opacity(
                    opacity: opacity,
                    child: Stack(
                      fit: StackFit.expand,
                      clipBehavior: Clip.none,
                      children: [
                        // Mode A (Agile Queue default): Sliding crimson circular trash badge
                        // whose lid smoothly swings open (`0° -> 42°`) proportionally to drag!
                        if (showTrash && trashOpacity > 0.01)
                          Positioned(
                            right: -56.0,
                            top: 0,
                            bottom: 0,
                            child: IgnorePointer(
                              child: Transform.translate(
                                offset: Offset(trashTx, 0.0),
                                child: Opacity(
                                  opacity: trashOpacity,
                                  child: Center(
                                    child: AnimatedScale(
                                      scale: armed ? 1.12 : 0.94,
                                      duration: const Duration(
                                        milliseconds: 140,
                                      ),
                                      curve: Curves.easeOutBack,
                                      child: Container(
                                        width: 48,
                                        height: 48,
                                        decoration: BoxDecoration(
                                          shape: BoxShape.circle,
                                          color: Color.lerp(
                                            const Color(0xFF4A1820),
                                            const Color(0xFFD93044),
                                            deleteProgress,
                                          ),
                                        ),
                                        alignment: Alignment.center,
                                        child: CustomPaint(
                                          size: const Size(22, 22),
                                          painter: _OpeningTrashCanPainter(
                                            openFraction: physics.removing
                                                ? 1.0
                                                : deleteProgress,
                                            color: Colors.white,
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),

                        // Mode B (Optional full-card crimson backdrop)
                        if (showFullBackdrop)
                          IgnorePointer(
                            child: Opacity(
                              opacity: (x.abs() / 60.0).clamp(0.0, 1.0),
                              child: Container(
                                decoration: BoxDecoration(
                                  borderRadius: BorderRadius.circular(
                                    borderRadius,
                                  ),
                                  gradient: LinearGradient(
                                    begin: Alignment.centerLeft,
                                    end: Alignment.centerRight,
                                    colors: armed
                                        ? const [
                                            Color(0xFFEF4444),
                                            Color(0xFFDC2626),
                                          ]
                                        : const [
                                            Color(0xFFF87171),
                                            Color(0xFFEF4444),
                                          ],
                                  ),
                                ),
                                padding: const EdgeInsets.only(right: 18),
                                alignment: Alignment.centerRight,
                                child: AnimatedScale(
                                  scale: armed ? 1.06 : 0.88,
                                  duration: const Duration(milliseconds: 150),
                                  curve: const Cubic(0.34, 1.56, 0.64, 1.0),
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      const Icon(
                                        Icons.delete_outline_rounded,
                                        size: 18,
                                        color: Colors.white,
                                      ),
                                      const SizedBox(width: 6),
                                      Text(
                                        armed
                                            ? deleteArmedLabel
                                            : deleteHintLabel,
                                        style: const TextStyle(
                                          fontSize: 12.5,
                                          fontWeight: FontWeight.w700,
                                          color: Colors.white,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          ),

                        // Sliding foreground row (adds progressive crimson tint ONLY while swiping!)
                        Transform.translate(
                          offset: Offset(x, 0.0),
                          child: DecoratedBox(
                            decoration: (enableSwipeVisual &&
                                    swipeDeleteVisual ==
                                        AgileSwipeDeleteVisual
                                            .openingTrashBadge &&
                                    deleteProgress > 0.01)
                                ? BoxDecoration(
                                    color: Color.lerp(
                                      Colors.transparent,
                                      const Color(0xFF8E1B2B),
                                      deleteProgress,
                                    ),
                                    borderRadius: BorderRadius.circular(
                                      borderRadius,
                                    ),
                                  )
                                : const BoxDecoration(),
                            child: onCardPointerDown != null
                                ? Listener(
                                    behavior: HitTestBehavior.opaque,
                                    onPointerDown: onCardPointerDown,
                                    child: cardChild,
                                  )
                                : cardChild,
                          ),
                        ),
                      ],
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

/// Custom vector trash can whose lid pivots smoothly open (`0° -> 42°`) as the user swipes left.
class _OpeningTrashCanPainter extends CustomPainter {
  const _OpeningTrashCanPainter({
    required this.openFraction,
    required this.color,
  });

  final double openFraction;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final h = size.height;
    final stroke = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.85
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;

    // Trash body (trapezoid with two vertical slots)
    final bodyPath = Path()
      ..moveTo(w * 0.24, h * 0.36)
      ..lineTo(w * 0.29, h * 0.86)
      ..quadraticBezierTo(w * 0.30, h * 0.91, w * 0.36, h * 0.91)
      ..lineTo(w * 0.64, h * 0.91)
      ..quadraticBezierTo(w * 0.70, h * 0.91, w * 0.71, h * 0.86)
      ..lineTo(w * 0.76, h * 0.36);
    canvas.drawPath(bodyPath, stroke);

    // Two inner vertical grooves
    canvas.drawLine(
      Offset(w * 0.42, h * 0.49),
      Offset(w * 0.43, h * 0.77),
      stroke,
    );
    canvas.drawLine(
      Offset(w * 0.58, h * 0.49),
      Offset(w * 0.57, h * 0.77),
      stroke,
    );

    // Hinged lid rotating cleanly UPWARD & OPEN around right pivot (`0° -> +42°` in Y-down space)
    final double clampedOpen = openFraction.clamp(0.0, 1.0);
    final pivot = Offset(w * 0.82, h * 0.28);
    final angle = clampedOpen * (42.0 * math.pi / 180.0);
    canvas.save();
    canvas.translate(0.0, -1.8 * clampedOpen);
    canvas.translate(pivot.dx, pivot.dy);
    canvas.rotate(angle);
    canvas.translate(-pivot.dx, -pivot.dy);

    // Lid horizontal bar
    canvas.drawLine(
      Offset(w * 0.16, h * 0.28),
      Offset(w * 0.84, h * 0.28),
      stroke,
    );
    // Lid top handle arch
    final handlePath = Path()
      ..moveTo(w * 0.38, h * 0.28)
      ..lineTo(w * 0.41, h * 0.15)
      ..lineTo(w * 0.59, h * 0.15)
      ..lineTo(w * 0.62, h * 0.28);
    canvas.drawPath(handlePath, stroke);

    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _OpeningTrashCanPainter oldDelegate) {
    return (oldDelegate.openFraction - openFraction).abs() > 0.01 ||
        oldDelegate.color != color;
  }
}
