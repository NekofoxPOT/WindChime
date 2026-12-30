import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart' show EagerGestureRecognizer;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:windchime/core/l10n/windchime_l10n.dart';
import 'package:windchime/core/platform/windchime_haptics.dart';
import 'package:windchime/core/state/windchime_state.dart';
import 'package:windchime/src/rust/api/commands/playback.dart' as rust_pb;
import 'package:windchime/src/rust/api/dto.dart';
import 'package:windchime/ui/agile_ui/agile_ui_theme.dart';
import 'package:windchime/ui/agile_ui/widgets/agile_spring_scroll.dart';
import 'package:windchime/ui/shared/windchime_icons.dart';

const Duration _kAgileQueueFlipDuration = Duration(milliseconds: 250);
const Duration _kAgileQueueRowSnapDuration = Duration(milliseconds: 300);
const Curve _kAgileQueueElasticCurve = Cubic(0.175, 0.885, 0.32, 1.275);

/// Page 0 (`播放列表` / Queue) for `agile_ui` (灵动) — Agile #7:
///
/// - Rounded-rectangle album art (`42×42`, radius `9`) to the left of Title/Artist.
/// - Fluid-style vertical 2-dot drag handle (`:`) on the right supporting:
///   - Vertical drag: smooth FLIP reorder across adjacent rows.
///   - Horizontal left-swipe: entire row tints progressively crimson red while a
///     circular trash indicator emerges on the right with its lid smoothly rotating
///     open (`0° -> -38°`) in proportion to drag distance!
class AgileQueuePage extends ConsumerStatefulWidget {
  const AgileQueuePage({super.key, required this.onOpenPlayer});

  final VoidCallback onOpenPlayer;

  @override
  ConsumerState<AgileQueuePage> createState() => _AgileQueuePageState();
}

class _AgileQueuePageState extends ConsumerState<AgileQueuePage>
    with AutomaticKeepAliveClientMixin, TickerProviderStateMixin {
  static const double _rowExtent = 66.0;
  final ScrollController _scrollController = ScrollController();
  late final AgileSpringScrollController _springScroll;
  bool _reordering = false;

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    _springScroll = AgileSpringScrollController(
      vsync: this,
      scrollController: _scrollController,
      defaultItemExtent: _rowExtent,
    );
  }

  @override
  void dispose() {
    _springScroll.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  void _scrollToCurrent() {
    final q = ref.read(queueProvider);
    final idx = q.currentIndex;
    if (idx == null || idx < 0 || !_scrollController.hasClients) return;
    final viewport = _scrollController.position.viewportDimension;
    final maxScroll = _scrollController.position.maxScrollExtent;
    final target = (idx * _rowExtent - viewport * 0.35).clamp(0.0, maxScroll);
    unawaited(
      _scrollController.animateTo(
        target,
        duration: const Duration(milliseconds: 360),
        curve: const Cubic(0.22, 1.06, 0.36, 1.0),
      ),
    );
  }

  /// Bijective keys even when duplicate `trackId`s appear in the queue.
  (Map<int, String>, Map<String, int>) _buildStableLoadedKeys(
    Map<int, QueueItemDto> loadedItems,
  ) {
    final sorted = loadedItems.keys.toList()..sort();
    final counts = <int, int>{};
    final indexToKey = <int, String>{};
    final keyToIndex = <String, int>{};
    for (final idx in sorted) {
      final tid = loadedItems[idx]!.trackId;
      final occ = counts[tid] ?? 0;
      counts[tid] = occ + 1;
      final k = 'aq_${tid}_$occ';
      indexToKey[idx] = k;
      keyToIndex[k] = idx;
    }
    return (indexToKey, keyToIndex);
  }

  Future<void> _shuffleTap(WindChimeL10n l10n) async {
    WindChimeHaptics.impact();
    if (ref.read(queueProvider).totalCount <= 1) {
      ref.read(toastProvider.notifier).show(l10n.queueShuffleInsufficientToast);
      return;
    }
    try {
      await rust_pb.shuffleQueue();
      ref.read(toastProvider.notifier).show(l10n.queueShuffledToast);
    } catch (e) {
      ref.read(toastProvider.notifier).show(l10n.formatError(e));
    }
  }

  Future<void> _shuffleLongPress(WindChimeL10n l10n) async {
    WindChimeHaptics.heavy();
    final next = !ref.read(uiPrefsProvider).queueShuffleLocked;
    await ref.read(uiPrefsProvider.notifier).setQueueShuffleLock(next);
    ref
        .read(toastProvider.notifier)
        .show(
          next ? l10n.shuffleLockEnabledToast : l10n.shuffleLockDisabledToast,
        );
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final queue = ref.watch(queueProvider);
    final shuffleLocked = ref.watch(
      uiPrefsProvider.select((s) => s.queueShuffleLocked),
    );
    final l10n = ref.watch(windChimeL10nProvider);
    final accent = Theme.of(context).colorScheme.primary;
    final media = MediaQuery.of(context);
    final topPad = math.max(media.padding.top, 34.0);
    final bottomPad = media.padding.bottom + 78.0 + 18.0;
    final (indexToKey, keyToIndex) = _buildStableLoadedKeys(queue.loadedItems);

    return ColoredBox(
      color: AgileUiColors.bg,
      child: Column(
        children: [
          Padding(
            padding: EdgeInsets.fromLTRB(22, topPad + 8, 16, 6),
            child: Row(
              children: [
                GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: _scrollToCurrent,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.baseline,
                    textBaseline: TextBaseline.alphabetic,
                    children: [
                      Text(
                        l10n.playlistHeaderTitle,
                        style: const TextStyle(
                          fontSize: 26,
                          fontWeight: FontWeight.w700,
                          letterSpacing: 0.2,
                          color: AgileUiColors.text,
                        ),
                      ),
                      const SizedBox(width: 10),
                      Text(
                        l10n.trackCountLabel(queue.totalCount),
                        style: const TextStyle(
                          fontSize: 12,
                          color: AgileUiColors.textSub,
                          fontFeatures: [FontFeature.tabularFigures()],
                        ),
                      ),
                    ],
                  ),
                ),
                const Spacer(),
                if (queue.currentIndex != null && queue.totalCount > 0)
                  AgileIconButton(
                    icon: Icons.my_location_rounded,
                    iconSize: 20,
                    semanticLabel: l10n.locatePlayingTrack,
                    onTap: () {
                      WindChimeHaptics.tap();
                      _scrollToCurrent();
                    },
                  ),
                Semantics(
                  button: true,
                  label: shuffleLocked
                      ? l10n.shuffleLockedSemantic
                      : l10n.shuffleQueueSemantic,
                  child: AgileSpringPress(
                    pressedScale: 0.88,
                    child: GestureDetector(
                      key: const ValueKey<String>('agile_queue_shuffle_btn'),
                      behavior: HitTestBehavior.opaque,
                      onTap: () => unawaited(_shuffleTap(l10n)),
                      onLongPress: () => unawaited(_shuffleLongPress(l10n)),
                      child: SizedBox(
                        width: 42,
                        height: 42,
                        child: Center(
                          child: Icon(
                            shuffleLocked
                                ? Icons.shuffle_on_rounded
                                : Icons.shuffle_rounded,
                            size: 21,
                            color: shuffleLocked ? accent : AgileUiColors.text,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),

          Expanded(
            child: queue.totalCount == 0
                ? Center(
                    child: Text(
                      l10n.isEn ? 'Queue is empty' : '播放列表为空',
                      style: const TextStyle(
                        fontSize: 13,
                        color: AgileUiColors.textSub,
                      ),
                    ),
                  )
                : NotificationListener<ScrollNotification>(
                    onNotification: _springScroll.handleNotification,
                    child: AgileSpringScrollScope(
                      controller: _springScroll,
                      child: CustomScrollView(
                        controller: _scrollController,
                        physics: _reordering
                            ? const NeverScrollableScrollPhysics()
                            : const BouncingScrollPhysics(
                                parent: AlwaysScrollableScrollPhysics(),
                              ),
                        slivers: [
                          SliverPadding(
                            padding: EdgeInsets.fromLTRB(
                              14,
                              4,
                              14,
                              bottomPad,
                            ),
                            sliver: SliverFixedExtentList(
                              itemExtent: _rowExtent,
                              delegate: SliverChildBuilderDelegate(
                                (context, index) {
                                  final item = queue.loadedItems[index];
                                  if (item == null) {
                                    WidgetsBinding.instance
                                        .addPostFrameCallback((_) {
                                          if (mounted) {
                                            ref
                                                .read(queueProvider.notifier)
                                                .ensureIndexLoaded(index);
                                          }
                                        });
                                    return SizedBox(
                                      key: ValueKey<String>(
                                        'agile_q_loading_$index',
                                      ),
                                      height: _rowExtent,
                                      child: Center(
                                        child: Text(
                                          l10n.loadingQueueItem,
                                          style: const TextStyle(
                                            fontSize: 12,
                                            color: AgileUiColors.textSub,
                                          ),
                                        ),
                                      ),
                                    );
                                  }
                                  final isCurrent =
                                      queue.currentIndex == index;
                                  final rowKey =
                                      indexToKey[index] ?? 'aq_idx_$index';
                                  return AgileSpringListItem(
                                    key: ValueKey<String>(rowKey),
                                    index: index,
                                    itemExtent: _rowExtent,
                                    topOffset: 4.0,
                                    enabled: !_reordering,
                                    child: _AgileQueueRow(
                                      key: ValueKey<String>(
                                        'agile_q_row_$rowKey',
                                      ),
                                      index: index,
                                      totalCount: queue.totalCount,
                                      item: item,
                                      isCurrent: isCurrent,
                                      accent: accent,
                                      l10n: l10n,
                                      onReorderActiveChanged: (active) {
                                        _springScroll.setPaused(active);
                                        if (_reordering != active && mounted) {
                                          setState(() => _reordering = active);
                                        }
                                      },
                                      onTapPlay: () {
                                        WindChimeHaptics.tap();
                                        unawaited(
                                          Future<void>.sync(
                                            () => rust_pb.playQueueIndex(
                                              index: index,
                                            ),
                                          ).catchError((_) {}),
                                        );
                                      },
                                      onRemove: () {
                                        WindChimeHaptics.impact();
                                        // Optimistic shift triggers smooth FLIP slide-up on all rows below (Agile #6)!
                                        ref
                                            .read(queueProvider.notifier)
                                            .removeOptimistic(index);
                                        unawaited(
                                          Future<void>.sync(
                                            () => rust_pb.removeQueueItem(
                                              index: index,
                                            ),
                                          ).catchError((_) {}),
                                        );
                                      },
                                      onSwapAdjacent: (fromIdx, targetIdx) {
                                        ref
                                            .read(queueProvider.notifier)
                                            .reorderOptimistic(
                                              fromIdx,
                                              targetIdx,
                                            );
                                        unawaited(
                                          Future<void>.sync(
                                            () => rust_pb.reorderQueueItem(
                                              fromIndex: fromIdx,
                                              toIndex: targetIdx,
                                            ),
                                          ).catchError((_) {}),
                                        );
                                      },
                                    ),
                                  );
                                },
                                childCount: queue.totalCount,
                                findChildIndexCallback: (key) {
                                  if (key is ValueKey<String>) {
                                    return keyToIndex[key.value];
                                  }
                                  return null;
                                },
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
          ),
        ],
      ),
    );
  }
}

enum _AgileHandleAxis { none, horizontalDelete, verticalReorder }

class _AgileQueueRow extends StatefulWidget {
  const _AgileQueueRow({
    super.key,
    required this.index,
    required this.totalCount,
    required this.item,
    required this.isCurrent,
    required this.accent,
    required this.l10n,
    required this.onReorderActiveChanged,
    required this.onTapPlay,
    required this.onRemove,
    required this.onSwapAdjacent,
  });

  final int index;
  final int totalCount;
  final QueueItemDto item;
  final bool isCurrent;
  final Color accent;
  final WindChimeL10n l10n;
  final ValueChanged<bool> onReorderActiveChanged;
  final VoidCallback onTapPlay;
  final VoidCallback onRemove;
  final void Function(int fromIndex, int targetIndex) onSwapAdjacent;

  @override
  State<_AgileQueueRow> createState() => _AgileQueueRowState();
}

class _AgileQueueRowState extends State<_AgileQueueRow>
    with SingleTickerProviderStateMixin {
  static const double _axisDeadzonePx = 8.0;
  static const double _deleteThresholdPx = 65.0;

  late final AnimationController _flipCtrl;
  double _flipFromDy = 0.0;

  _AgileHandleAxis _axisLock = _AgileHandleAxis.none;
  Offset _dragOrigin = Offset.zero;
  double _slotAnchorY = 0.0;
  double _dragFollowDy = 0.0;
  double _swipeLeftDx = 0.0;
  double _frozenTrashDx = 0.0;
  bool _trashVisible = false;
  bool _crossedDeleteThreshold = false;
  bool _deletingOut = false;
  bool _handleTouchActive = false;
  int? _activePointerId;
  DateTime _lastSwapTime = DateTime.fromMillisecondsSinceEpoch(0);

  @override
  void initState() {
    super.initState();
    _flipCtrl = AnimationController(
      vsync: this,
      duration: _kAgileQueueFlipDuration,
      value: 1.0,
    );
  }

  @override
  void didUpdateWidget(covariant _AgileQueueRow oldWidget) {
    super.didUpdateWidget(oldWidget);
    // Skip backward FLIP on the actively dragged row itself so it stays glued under finger!
    if (oldWidget.index != widget.index &&
        !_deletingOut &&
        _axisLock != _AgileHandleAxis.verticalReorder) {
      final currentOffset = _currentFlipDy();
      final shift =
          (oldWidget.index - widget.index) * _AgileQueuePageState._rowExtent;
      _flipFromDy = currentOffset + shift;
      _flipCtrl.forward(from: 0.0);
    }
  }

  double _currentFlipDy() {
    if (_flipCtrl.isCompleted || _flipFromDy == 0.0) return 0.0;
    final t = _kAgileQueueElasticCurve.transform(_flipCtrl.value);
    return _flipFromDy * (1.0 - t);
  }

  @override
  void dispose() {
    if (_handleTouchActive) {
      widget.onReorderActiveChanged(false);
    }
    _flipCtrl.dispose();
    super.dispose();
  }

  void _onHandlePointerDown(PointerDownEvent e) {
    if (_activePointerId != null || _deletingOut) return;
    _activePointerId = e.pointer;
    // Lock outer list scrolling at 0ms on pointer-down (matching Fluid UI's proven
    // handle design) so `CustomScrollView` NEVER steals vertical reorder drags!
    _handleTouchActive = true;
    widget.onReorderActiveChanged(true);
    _dragOrigin = e.position;
    _slotAnchorY = e.position.dy;
    _dragFollowDy = 0.0;
    _axisLock = _AgileHandleAxis.none;
    _swipeLeftDx = 0.0;
    _crossedDeleteThreshold = false;
  }

  void _onHandlePointerMove(PointerMoveEvent e) {
    if (e.pointer != _activePointerId || _deletingOut) return;
    final delta = e.position - _dragOrigin;
    if (_axisLock == _AgileHandleAxis.none) {
      if (delta.distance < _axisDeadzonePx) return;
      final nextLock = delta.dx.abs() > delta.dy.abs()
          ? _AgileHandleAxis.horizontalDelete
          : _AgileHandleAxis.verticalReorder;
      if (nextLock == _AgileHandleAxis.verticalReorder) {
        _slotAnchorY = e.position.dy;
        WindChimeHaptics.tap();
      }
      setState(() {
        _axisLock = nextLock;
        if (nextLock == _AgileHandleAxis.horizontalDelete) {
          _trashVisible = true;
        }
      });
    }

    if (_axisLock == _AgileHandleAxis.horizontalDelete) {
      final clamped = delta.dx.clamp(-140.0, 0.0);
      final crossed = clamped.abs() >= _deleteThresholdPx;
      if (crossed != _crossedDeleteThreshold) {
        WindChimeHaptics.heavy();
        _crossedDeleteThreshold = crossed;
      }
      setState(() {
        _swipeLeftDx = clamped;
        _trashVisible = true;
      });
    } else if (_axisLock == _AgileHandleAxis.verticalReorder) {
      var dy = e.position.dy - _slotAnchorY;
      final now = DateTime.now();
      const double swapThreshold = _AgileQueuePageState._rowExtent * 0.50;
      if (dy.abs() >= swapThreshold &&
          now.difference(_lastSwapTime).inMilliseconds >= 90) {
        final dir = dy > 0 ? 1 : -1;
        final fromIdx = widget.index;
        final target = fromIdx + dir;
        if (target >= 0 && target < widget.totalCount) {
          _lastSwapTime = now;
          _slotAnchorY += dir * _AgileQueuePageState._rowExtent;
          dy -= dir * _AgileQueuePageState._rowExtent;
          WindChimeHaptics.tick();
          widget.onSwapAdjacent(fromIdx, target);
        }
      }
      setState(() {
        _dragFollowDy = dy.clamp(
          -_AgileQueuePageState._rowExtent * 0.85,
          _AgileQueuePageState._rowExtent * 0.85,
        );
      });
    }
  }

  Future<void> _onHandlePointerUp(PointerUpEvent e) async {
    if (e.pointer != _activePointerId) return;
    _activePointerId = null;
    if (_handleTouchActive) {
      _handleTouchActive = false;
      widget.onReorderActiveChanged(false);
    }

    final shouldDelete =
        _axisLock == _AgileHandleAxis.horizontalDelete &&
        _swipeLeftDx.abs() >= _deleteThresholdPx;

    if (shouldDelete) {
      setState(() {
        _frozenTrashDx = _swipeLeftDx;
        _deletingOut = true;
        _trashVisible = false;
        _swipeLeftDx = -420.0;
        _dragFollowDy = 0.0;
      });
      await Future<void>.delayed(const Duration(milliseconds: 220));
      if (!mounted) return;
      widget.onRemove();
      return;
    }

    // Smooth spring settle back into final vertical slot instead of 0ms jump
    final residualDy = _axisLock == _AgileHandleAxis.verticalReorder
        ? _dragFollowDy
        : 0.0;
    setState(() {
      _axisLock = _AgileHandleAxis.none;
      _swipeLeftDx = 0.0;
      _dragFollowDy = 0.0;
      _trashVisible = false;
      _crossedDeleteThreshold = false;
      if (residualDy.abs() > 0.5) {
        _flipFromDy = residualDy;
        _flipCtrl.forward(from: 0.0);
      }
    });
  }

  void _onHandlePointerCancel(PointerCancelEvent e) {
    if (e.pointer != _activePointerId) return;
    _activePointerId = null;
    if (_handleTouchActive) {
      _handleTouchActive = false;
      widget.onReorderActiveChanged(false);
    }
    if (!mounted || _deletingOut) return;
    final residualDy = _axisLock == _AgileHandleAxis.verticalReorder
        ? _dragFollowDy
        : 0.0;
    // Cancel NEVER deletes — always spring cleanly back to rest!
    setState(() {
      _axisLock = _AgileHandleAxis.none;
      _swipeLeftDx = 0.0;
      _dragFollowDy = 0.0;
      _trashVisible = false;
      _crossedDeleteThreshold = false;
      if (residualDy.abs() > 0.5) {
        _flipFromDy = residualDy;
        _flipCtrl.forward(from: 0.0);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final bool draggingHoriz =
        _axisLock == _AgileHandleAxis.horizontalDelete && !_deletingOut;
    final bool reorderingThis = _axisLock == _AgileHandleAxis.verticalReorder;
    final double deleteProgress = (_swipeLeftDx.abs() / _deleteThresholdPx)
        .clamp(0.0, 1.0);
    final double trashTx = _deletingOut ? _frozenTrashDx : _swipeLeftDx;

    // Whole row smoothly turns crimson red as user drags left to delete!
    final Color rowBg = Color.lerp(
      reorderingThis ? AgileUiColors.surfaceActive : Colors.transparent,
      const Color(0xFF8E1B2B),
      deleteProgress,
    )!;
    final Color rowBorder = deleteProgress > 0.02
        ? Color.lerp(
            Colors.transparent,
            const Color(0xFFE55365),
            deleteProgress,
          )!
        : (reorderingThis
              ? widget.accent.withValues(alpha: 0.55)
              : Colors.transparent);

    return AnimatedBuilder(
      animation: _flipCtrl,
      builder: (context, child) {
        final dy = reorderingThis ? _dragFollowDy : _currentFlipDy();
        return dy == 0.0
            ? child!
            : Transform.translate(offset: Offset(0, dy), child: child);
      },
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 3),
        child: Stack(
          clipBehavior: Clip.none,
          alignment: Alignment.centerLeft,
          children: [
            // Sliding red circular trash badge with smoothly opening lid (0° -> -38°)!
            Positioned(
              right: -64.0,
              top: 0,
              bottom: 0,
              child: IgnorePointer(
                child: AnimatedContainer(
                  duration: draggingHoriz
                      ? Duration.zero
                      : _kAgileQueueRowSnapDuration,
                  curve: _kAgileQueueElasticCurve,
                  transform: Matrix4.translationValues(trashTx, 0, 0),
                  child: AnimatedOpacity(
                    opacity: _trashVisible ? 1.0 : 0.0,
                    duration: const Duration(milliseconds: 140),
                    child: Center(
                      child: AnimatedScale(
                        scale: _crossedDeleteThreshold ? 1.12 : 0.94,
                        duration: const Duration(milliseconds: 140),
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
                              openFraction: deleteProgress,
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

            // Sliding row body with rounded-rectangle album art + Fluid 2-dot handle
            AnimatedContainer(
              duration: draggingHoriz
                  ? Duration.zero
                  : _kAgileQueueRowSnapDuration,
              curve: _deletingOut ? Curves.ease : _kAgileQueueElasticCurve,
              transform: Matrix4.translationValues(_swipeLeftDx, 0, 0),
              decoration: BoxDecoration(
                color: rowBg,
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: rowBorder, width: 1.0),
              ),
              child: AnimatedOpacity(
                opacity: _deletingOut ? 0.0 : 1.0,
                duration: const Duration(milliseconds: 200),
                child: SizedBox(
                  height: 60,
                  child: Row(
                    children: [
                      Expanded(
                        child: AgileSpringPress(
                          pressedScale: 0.97,
                          enabled:
                              !reorderingThis && !draggingHoriz && !_deletingOut,
                          child: GestureDetector(
                            behavior: HitTestBehavior.opaque,
                            onTap: () {
                              if (_axisLock != _AgileHandleAxis.none ||
                                  _deletingOut) {
                                return;
                              }
                              widget.onTapPlay();
                            },
                            child: Padding(
                              padding: const EdgeInsets.only(left: 8, right: 6),
                              child: Row(
                                children: [
                                  // Rounded-rectangle album art to the left of Title/Artist (Agile #7)
                                  AgileCoverBox(
                                    coverPath: widget.item.thumbCoverPath,
                                    size: 42,
                                    borderRadius: 9,
                                    cacheWidth: 96,
                                    placeholderIconSize: 18,
                                  ),
                                  const SizedBox(width: 12),
                                  Expanded(
                                    child: Column(
                                      mainAxisAlignment:
                                          MainAxisAlignment.center,
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Text(
                                          widget.item.title,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(
                                            fontSize: 14,
                                            fontWeight: FontWeight.w500,
                                            color: deleteProgress > 0.35
                                                ? Colors.white
                                                : (widget.isCurrent
                                                      ? widget.accent
                                                      : AgileUiColors.text),
                                          ),
                                        ),
                                        const SizedBox(height: 3),
                                        Text(
                                          widget.l10n.localizeArtist(
                                            widget.item.artistDisplay,
                                          ),
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(
                                            fontSize: 11.5,
                                            color: deleteProgress > 0.35
                                                ? Colors.white.withValues(
                                                    alpha: 0.82,
                                                  )
                                                : AgileUiColors.textSub,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                      // Fluid-style right 2-dot handle: `EagerGestureRecognizer` claims
                      // the arena at t=0ms on pointer-down (zero 1-frame scroll leak into
                      // CustomScrollView), while raw `Listener` drives 0ms reorder & swipe-delete!
                      RawGestureDetector(
                        behavior: HitTestBehavior.opaque,
                        gestures: <Type, GestureRecognizerFactory>{
                          EagerGestureRecognizer:
                              GestureRecognizerFactoryWithHandlers<
                                EagerGestureRecognizer
                              >(
                                () => EagerGestureRecognizer(),
                                (_) {},
                              ),
                        },
                        child: Listener(
                          behavior: HitTestBehavior.opaque,
                          onPointerDown: _onHandlePointerDown,
                          onPointerMove: _onHandlePointerMove,
                          onPointerUp: (e) => unawaited(_onHandlePointerUp(e)),
                          onPointerCancel: _onHandlePointerCancel,
                          child: SizedBox(
                            width: 48,
                            height: 60,
                            child: Center(
                              key: ValueKey<String>(
                                'agile_q_handle_${widget.index}',
                              ),
                              child: WindChimeIcon(
                                WindChimeIconData.dragHandle,
                                size: 20,
                                color: deleteProgress > 0.35
                                    ? Colors.white
                                    : (reorderingThis
                                          ? widget.accent
                                          : AgileUiColors.textSub),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Custom vector trash can whose lid pivots smoothly open (`0° -> -38°`) as the user swipes left.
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

    // Hinged lid rotating cleanly UPWARD & OPEN around right pivot (`openFraction`: 0 -> +42 deg in Y-down screen space)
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
