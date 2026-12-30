import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:windchime/core/l10n/windchime_l10n.dart';
import 'package:windchime/core/platform/windchime_haptics.dart';
import 'package:windchime/core/state/navigation_state.dart';
import 'package:windchime/core/state/windchime_state.dart';
import 'package:windchime/src/rust/api/commands/playback.dart' as rust_pb;
import 'package:windchime/src/rust/api/dto.dart';
import 'package:windchime/ui/native_ui/native_ui_theme.dart';

const Duration _kQueueFlipDuration = Duration(milliseconds: 250);
const Duration _kQueueRowSnapDuration = Duration(milliseconds: 300);
const Curve _kQueueElasticCurve = Cubic(0.175, 0.885, 0.32, 1.275);

/// Tab 0 (`列表` / Playback Queue) for `native_ui` (简约):
///
/// - Pure-black native Material 3 `AppBar` with track counter, locate-current button,
///   and one-tap shuffle / reliable long-press auto-shuffle lock button (no Tooltip swallow).
/// - Fluid-style axis-locked reorder & left-swipe delete driven from the 3-horizontal-bar
///   handle (`Icons.menu_rounded`) with smooth 250ms FLIP animations.
class NativeQueuePage extends ConsumerStatefulWidget {
  const NativeQueuePage({super.key});

  @override
  ConsumerState<NativeQueuePage> createState() => _NativeQueuePageState();
}

class _NativeQueuePageState extends ConsumerState<NativeQueuePage>
    with AutomaticKeepAliveClientMixin {
  static const double _itemExtent = 64.0;
  final ScrollController _scrollController = ScrollController();
  bool _reordering = false;

  @override
  bool get wantKeepAlive => true;

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  /// Generates unique stable keys even if the same `trackId` appears multiple times
  /// in the queue so `findChildIndexCallback` stays strictly bijective.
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
      final k = 'nq_${tid}_$occ';
      indexToKey[idx] = k;
      keyToIndex[k] = idx;
    }
    return (indexToKey, keyToIndex);
  }

  void _scrollToCurrent({bool animate = true}) {
    final q = ref.read(queueProvider);
    final idx = q.currentIndex;
    if (idx == null || idx < 0 || !_scrollController.hasClients) return;
    final viewport = _scrollController.position.viewportDimension;
    final maxScroll = _scrollController.position.maxScrollExtent;
    final target = (idx * _itemExtent - viewport * 0.35).clamp(0.0, maxScroll);
    if (animate) {
      unawaited(
        _scrollController.animateTo(
          target,
          duration: const Duration(milliseconds: 220),
          curve: Curves.easeOutCubic,
        ),
      );
    } else {
      _scrollController.jumpTo(target);
    }
  }

  Future<void> _handleShuffleTap(WindChimeL10n l10n) async {
    WindChimeHaptics.impact();
    final q = ref.read(queueProvider);
    if (q.totalCount <= 1) {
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

  Future<void> _handleShuffleLongPress(WindChimeL10n l10n) async {
    WindChimeHaptics.heavy();
    final locked = ref.read(uiPrefsProvider).queueShuffleLocked;
    final next = !locked;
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

    ref.listen<int>(
      shellNavigationProvider.select((s) => s.queueScrollRequestSeq),
      (_, _) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _scrollToCurrent();
        });
      },
    );

    final curDisplay = queue.currentIndex != null && queue.totalCount > 0
        ? '${queue.currentIndex! + 1} / ${queue.totalCount}'
        : '${queue.totalCount}';
    final (indexToKey, keyToIndex) = _buildStableLoadedKeys(queue.loadedItems);

    return Scaffold(
      backgroundColor: NativeUiColors.background,
      appBar: AppBar(
        title: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => _scrollToCurrent(),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(l10n.playlistHeaderTitle),
              const SizedBox(width: 8),
              Text(
                curDisplay,
                style: const TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w500,
                  color: NativeUiColors.textSecondary,
                  fontFeatures: [FontFeature.tabularFigures()],
                ),
              ),
            ],
          ),
        ),
        actions: [
          if (queue.currentIndex != null && queue.totalCount > 0)
            IconButton(
              tooltip: l10n.locatePlayingTrack,
              onPressed: () {
                WindChimeHaptics.tap();
                _scrollToCurrent();
              },
              icon: const Icon(Icons.my_location_rounded, size: 20),
            ),
          // Single Semantics + InkWell (NO nested IconButton / Tooltip swallowing long-press — Native #2!)
          Semantics(
            button: true,
            label: shuffleLocked
                ? l10n.shuffleLockedSemantic
                : l10n.shuffleQueueSemantic,
            child: Material(
              type: MaterialType.transparency,
              child: InkWell(
                key: const ValueKey<String>('native_queue_shuffle_btn'),
                borderRadius: BorderRadius.circular(22),
                onTap: () => unawaited(_handleShuffleTap(l10n)),
                onLongPress: () => unawaited(_handleShuffleLongPress(l10n)),
                child: SizedBox(
                  width: 44,
                  height: 44,
                  child: Center(
                    child: Icon(
                      shuffleLocked
                          ? Icons.shuffle_on_rounded
                          : Icons.shuffle_rounded,
                      size: 22,
                      color: shuffleLocked
                          ? accent
                          : NativeUiColors.textPrimary,
                    ),
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(width: 4),
        ],
        bottom: const PreferredSize(
          preferredSize: Size.fromHeight(1),
          child: Divider(
            height: 1,
            thickness: 0.8,
            color: NativeUiColors.divider,
          ),
        ),
      ),
      body: queue.totalCount == 0
          ? Center(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 28),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(
                      Icons.queue_music_rounded,
                      size: 44,
                      color: NativeUiColors.textMuted,
                    ),
                    const SizedBox(height: 12),
                    Text(
                      l10n.emptyQueuePrompt,
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                        fontSize: 14,
                        color: NativeUiColors.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
            )
          : NativeFastScrollbar(
              controller: _scrollController,
              child: CustomScrollView(
                controller: _scrollController,
                physics: _reordering
                    ? const NeverScrollableScrollPhysics()
                    : const BouncingScrollPhysics(
                        parent: AlwaysScrollableScrollPhysics(),
                      ),
                slivers: [
                  SliverFixedExtentList(
                    itemExtent: _itemExtent,
                    delegate: SliverChildBuilderDelegate(
                      (context, index) {
                        final item = queue.loadedItems[index];
                        if (item == null) {
                          WidgetsBinding.instance.addPostFrameCallback((_) {
                            if (mounted) {
                              ref
                                  .read(queueProvider.notifier)
                                  .ensureIndexLoaded(index);
                            }
                          });
                          return ListTile(
                            key: ValueKey<String>('nq_slot_$index'),
                            dense: true,
                            title: Text(
                              l10n.loadingQueueItem,
                              style: const TextStyle(
                                fontSize: 13,
                                color: NativeUiColors.textMuted,
                              ),
                            ),
                          );
                        }
                        final isCurrent = queue.currentIndex == index;
                        return _NativeQueueRow(
                          key: ValueKey<String>(
                            indexToKey[index] ?? 'nq_idx_$index',
                          ),
                          index: index,
                          totalCount: queue.totalCount,
                          item: item,
                          isCurrent: isCurrent,
                          accent: accent,
                          l10n: l10n,
                          onReorderActiveChanged: (active) {
                            if (_reordering != active && mounted) {
                              setState(() => _reordering = active);
                            }
                          },
                          onTap: () {
                            WindChimeHaptics.tap();
                            unawaited(rust_pb.playQueueIndex(index: index));
                          },
                          onRemove: () {
                            WindChimeHaptics.impact();
                            ref
                                .read(queueProvider.notifier)
                                .removeOptimistic(index);
                            unawaited(rust_pb.removeQueueItem(index: index));
                          },
                          onSwapAdjacent: (fromIdx, targetIdx) {
                            ref
                                .read(queueProvider.notifier)
                                .reorderOptimistic(fromIdx, targetIdx);
                            unawaited(
                              rust_pb.reorderQueueItem(
                                fromIndex: fromIdx,
                                toIndex: targetIdx,
                              ),
                            );
                          },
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
                ],
              ),
            ),
    );
  }
}

enum _NativeHandleAxis { none, horizontalDelete, verticalReorder }

class _NativeQueueRow extends StatefulWidget {
  const _NativeQueueRow({
    super.key,
    required this.index,
    required this.totalCount,
    required this.item,
    required this.isCurrent,
    required this.accent,
    required this.l10n,
    required this.onReorderActiveChanged,
    required this.onTap,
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
  final VoidCallback onTap;
  final VoidCallback onRemove;
  final void Function(int fromIndex, int targetIndex) onSwapAdjacent;

  @override
  State<_NativeQueueRow> createState() => _NativeQueueRowState();
}

class _NativeQueueRowState extends State<_NativeQueueRow>
    with SingleTickerProviderStateMixin {
  static const double _axisDeadzonePx = 8.0;
  static const double _deleteThresholdPx = 65.0;

  late final AnimationController _flipCtrl;
  double _flipFromDy = 0.0;

  _NativeHandleAxis _axisLock = _NativeHandleAxis.none;
  Offset _dragOrigin = Offset.zero;
  double _slotAnchorY = 0.0;
  double _dragFollowDy = 0.0;
  double _swipeLeftDx = 0.0;
  double _frozenTrashDx = 0.0;
  bool _trashVisible = false;
  bool _crossedDeleteThreshold = false;
  bool _deletingOut = false;
  bool _handleTouchActive = false;
  DateTime _lastSwapTime = DateTime.fromMillisecondsSinceEpoch(0);

  @override
  void initState() {
    super.initState();
    _flipCtrl = AnimationController(
      vsync: this,
      duration: _kQueueFlipDuration,
      value: 1.0,
    );
  }

  @override
  void didUpdateWidget(covariant _NativeQueueRow oldWidget) {
    super.didUpdateWidget(oldWidget);
    // Skip backward FLIP on the actively dragged row itself so it stays glued under finger!
    if (oldWidget.index != widget.index &&
        !_deletingOut &&
        _axisLock != _NativeHandleAxis.verticalReorder) {
      final currentOffset = _currentFlipDy();
      final shift =
          (oldWidget.index - widget.index) * _NativeQueuePageState._itemExtent;
      _flipFromDy = currentOffset + shift;
      _flipCtrl.forward(from: 0.0);
    }
  }

  double _currentFlipDy() {
    if (_flipCtrl.isCompleted || _flipFromDy == 0.0) return 0.0;
    final t = _kQueueElasticCurve.transform(_flipCtrl.value);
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

  void _onHandleStart(DragStartDetails d) {
    _handleTouchActive = true;
    widget.onReorderActiveChanged(true);
    _dragOrigin = d.globalPosition;
    _slotAnchorY = d.globalPosition.dy;
    _dragFollowDy = 0.0;
    _axisLock = _NativeHandleAxis.none;
    _swipeLeftDx = 0.0;
    _crossedDeleteThreshold = false;
  }

  void _onHandleUpdate(DragUpdateDetails d) {
    final delta = d.globalPosition - _dragOrigin;
    if (_axisLock == _NativeHandleAxis.none) {
      if (delta.distance < _axisDeadzonePx) return;
      final nextLock = delta.dx.abs() > delta.dy.abs()
          ? _NativeHandleAxis.horizontalDelete
          : _NativeHandleAxis.verticalReorder;
      if (nextLock == _NativeHandleAxis.verticalReorder) {
        _slotAnchorY = d.globalPosition.dy;
      }
      setState(() {
        _axisLock = nextLock;
        if (nextLock == _NativeHandleAxis.horizontalDelete) {
          _trashVisible = true;
        }
      });
    }

    if (_axisLock == _NativeHandleAxis.horizontalDelete) {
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
    } else if (_axisLock == _NativeHandleAxis.verticalReorder) {
      var dy = d.globalPosition.dy - _slotAnchorY;
      final now = DateTime.now();
      const double swapThreshold = _NativeQueuePageState._itemExtent * 0.52;
      if (dy.abs() >= swapThreshold &&
          now.difference(_lastSwapTime).inMilliseconds >= 95) {
        final dir = dy > 0 ? 1 : -1;
        final fromIdx = widget.index;
        final target = fromIdx + dir;
        if (target >= 0 && target < widget.totalCount) {
          _lastSwapTime = now;
          _slotAnchorY += dir * _NativeQueuePageState._itemExtent;
          dy -= dir * _NativeQueuePageState._itemExtent;
          WindChimeHaptics.tick();
          widget.onSwapAdjacent(fromIdx, target);
        }
      }
      setState(() {
        _dragFollowDy = dy.clamp(
          -_NativeQueuePageState._itemExtent * 0.85,
          _NativeQueuePageState._itemExtent * 0.85,
        );
      });
    }
  }

  Future<void> _onHandleEnd(DragEndDetails _) async {
    if (_handleTouchActive) {
      _handleTouchActive = false;
      widget.onReorderActiveChanged(false);
    }

    final shouldDelete =
        _axisLock == _NativeHandleAxis.horizontalDelete &&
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

    setState(() {
      _axisLock = _NativeHandleAxis.none;
      _swipeLeftDx = 0.0;
      _dragFollowDy = 0.0;
      _trashVisible = false;
      _crossedDeleteThreshold = false;
    });
  }

  void _onHandleCancel() {
    if (_handleTouchActive) {
      _handleTouchActive = false;
      widget.onReorderActiveChanged(false);
    }
    if (!mounted || _deletingOut) return;
    // Cancel NEVER deletes — always spring cleanly back to rest!
    setState(() {
      _axisLock = _NativeHandleAxis.none;
      _swipeLeftDx = 0.0;
      _dragFollowDy = 0.0;
      _trashVisible = false;
      _crossedDeleteThreshold = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    final artist = widget.l10n.localizeArtist(widget.item.artistDisplay);
    final spec = formatNativeAudioTag(
      sampleRateHz: widget.item.sampleRateHz,
      bitDepth: widget.item.bitDepth,
      formatName: '',
    );
    final subtitle = spec.isNotEmpty ? '$artist · $spec' : artist;

    final bool draggingHoriz =
        _axisLock == _NativeHandleAxis.horizontalDelete && !_deletingOut;
    final bool reorderingThis = _axisLock == _NativeHandleAxis.verticalReorder;
    final double deleteProgress = (_swipeLeftDx.abs() / _deleteThresholdPx)
        .clamp(0.0, 1.0);
    final double trashTx = _deletingOut ? _frozenTrashDx : _swipeLeftDx;

    final Color baseBg = widget.isCurrent
        ? widget.accent.withValues(alpha: 0.08)
        : Colors.transparent;
    final Color rowBg = deleteProgress > 0.01
        ? Color.lerp(baseBg, const Color(0xFF8E1B2B), deleteProgress)!
        : (reorderingThis ? NativeUiColors.surfaceHighlight : baseBg);

    return AnimatedBuilder(
      animation: _flipCtrl,
      builder: (context, child) {
        final dy = reorderingThis ? _dragFollowDy : _currentFlipDy();
        return dy == 0.0
            ? child!
            : Transform.translate(offset: Offset(0, dy), child: child);
      },
      child: Stack(
        clipBehavior: Clip.none,
        alignment: Alignment.centerLeft,
        children: [
          // Circular delete indicator sliding in from right during left swipe
          Positioned(
            right: -60.0,
            top: 0,
            bottom: 0,
            child: IgnorePointer(
              child: AnimatedContainer(
                duration: draggingHoriz
                    ? Duration.zero
                    : _kQueueRowSnapDuration,
                curve: _kQueueElasticCurve,
                transform: Matrix4.translationValues(trashTx, 0, 0),
                child: AnimatedOpacity(
                  opacity: _trashVisible ? 1.0 : 0.0,
                  duration: const Duration(milliseconds: 140),
                  child: Center(
                    child: Container(
                      width: 44,
                      height: 44,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: Color.lerp(
                          const Color(0xFF4A1820),
                          const Color(0xFFD93044),
                          deleteProgress,
                        ),
                      ),
                      alignment: Alignment.center,
                      child: const Icon(
                        Icons.delete_outline_rounded,
                        size: 21,
                        color: Colors.white,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),

          // Sliding row content
          AnimatedContainer(
            duration: draggingHoriz
                ? Duration.zero
                : _kQueueRowSnapDuration,
            curve: _deletingOut ? Curves.ease : _kQueueElasticCurve,
            transform: Matrix4.translationValues(_swipeLeftDx, 0, 0),
            color: rowBg,
            child: AnimatedOpacity(
              opacity: _deletingOut ? 0.0 : 1.0,
              duration: const Duration(milliseconds: 190),
              child: SizedBox(
                height: _NativeQueuePageState._itemExtent,
                child: Row(
                  children: [
                    Expanded(
                      child: InkWell(
                        onTap: () {
                          if (_axisLock != _NativeHandleAxis.none ||
                              _deletingOut) {
                            return;
                          }
                          widget.onTap();
                        },
                        child: Padding(
                          padding: const EdgeInsets.only(left: 14, right: 6),
                          child: Row(
                            children: [
                              NativeCoverArt(
                                coverPath: widget.item.thumbCoverPath,
                                size: 44,
                                borderRadius: 6,
                                cacheWidth: 96,
                              ),
                              const SizedBox(width: 12),
                              Expanded(
                                child: Column(
                                  mainAxisAlignment: MainAxisAlignment.center,
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      widget.item.title,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        fontSize: 14.5,
                                        fontWeight: widget.isCurrent
                                            ? FontWeight.w700
                                            : FontWeight.w500,
                                        color: deleteProgress > 0.35
                                            ? Colors.white
                                            : (widget.isCurrent
                                                  ? widget.accent
                                                  : NativeUiColors.textPrimary),
                                      ),
                                    ),
                                    const SizedBox(height: 2),
                                    Text(
                                      subtitle,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        fontSize: 12,
                                        color: deleteProgress > 0.35
                                            ? Colors.white.withValues(
                                                alpha: 0.85,
                                              )
                                            : NativeUiColors.textSecondary,
                                        fontFeatures: const [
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
                      ),
                    ),
                    // 3-horizontal-bar handle (`Icons.menu_rounded` — Native #1):
                    // RawGestureDetector claims drag arena immediately over CustomScrollView.
                    RawGestureDetector(
                      behavior: HitTestBehavior.opaque,
                      gestures: <Type, GestureRecognizerFactory>{
                        PanGestureRecognizer:
                            GestureRecognizerFactoryWithHandlers<
                              PanGestureRecognizer
                            >(
                              () => PanGestureRecognizer(
                                debugOwner: this,
                              ),
                              (PanGestureRecognizer instance) {
                                instance
                                  ..onStart = _onHandleStart
                                  ..onUpdate = _onHandleUpdate
                                  ..onEnd = (d) {
                                    unawaited(_onHandleEnd(d));
                                  }
                                  ..onCancel = _onHandleCancel;
                              },
                            ),
                      },
                      child: SizedBox(
                        width: 48,
                        height: _NativeQueuePageState._itemExtent,
                        child: Center(
                          child: Icon(
                            Icons.menu_rounded,
                            size: 20,
                            color: deleteProgress > 0.35
                                ? Colors.white
                                : (reorderingThis
                                      ? widget.accent
                                      : NativeUiColors.textMuted),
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
    );
  }
}
