import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:windchime/core/platform/windchime_haptics.dart';
import 'package:windchime/core/state/navigation_state.dart';
import 'package:windchime/core/state/windchime_state.dart';
import 'package:windchime/ui/fluid_ui/theme/windchime_glass_theme.dart';
import 'package:windchime/core/l10n/windchime_l10n.dart';
import 'package:windchime/ui/fluid_ui/theme/windchime_motion.dart';
import 'package:windchime/ui/fluid_ui/widgets/ambient_cover_backdrop.dart';
import 'package:windchime/ui/fluid_ui/widgets/feather_mask.dart';
import 'package:windchime/ui/fluid_ui/widgets/glass_container.dart';
import 'package:windchime/ui/fluid_ui/widgets/glass_scrollbar.dart';
import 'package:windchime/ui/fluid_ui/widgets/marquee_text.dart';
import 'package:windchime/ui/fluid_ui/widgets/tactile_glass_button.dart';
import 'package:windchime/ui/fluid_ui/widgets/windchime_icons.dart';
import 'package:windchime/src/rust/api/commands/playback.dart' as rust_pb;
import 'package:windchime/src/rust/api/dto.dart';

/// Page 0: 1:1 Native Virtualized Play Queue reproducing `play_list/`:
///
/// - Top frosted header (`queue_show.css`): `90% × 50px`, `border-radius: 12.5px`,
///   `blur(10px)` with left title `播放列表` and right `current / total` counter;
///   tapping smoothly locates the currently playing track!
/// - Auto-updates highlight & smooth-centers when switching songs from anywhere.
/// - Queue rows (`slide.css`): `50px` tall pill capsules (`radius 25`), `26×26` cover,
///   unified pure `active_color` title highlight, 3-line neutral right-aligned audio specs,
///   2-dot right drag handle with 8px axis lock:
///   - Horizontal left swipe: independent `50×50` circular glass trash button (original SVG)
///     at `right: -70px` (20px gap) follows 1:1 in lockstep, turns `active_color` + haptic at
///     `>= 65px`, and spring-snaps back right on cancel (`300ms jelly`). Deleting the active
///     track automatically advances & plays the next song in Rust!
///   - Vertical drag: locks list scroll, keeps row state alive via occurrence-based stable
///     keys, swaps slots with `150ms` cooldown + haptic, and animates BOTH swapped rows
///     via true `250ms` FLIP spring displacement matching `play_list/js/function.js:159-173`!
/// - Row tap uses Flutter's native gesture arena (`GestureDetector.onTap`) plus scroll-aware
///   press feedback so slow scrolling or braking a fling NEVER accidentally starts a song!
class WindChimeQueuePage extends ConsumerStatefulWidget {
  const WindChimeQueuePage({super.key});

  @override
  ConsumerState<WindChimeQueuePage> createState() => _WindChimeQueuePageState();
}

class _WindChimeQueuePageState extends ConsumerState<WindChimeQueuePage>
    with AutomaticKeepAliveClientMixin {
  static const double _rowHeight = 50.0;
  static const double _rowBottomMargin = 12.5;
  static const double _rowExtent = _rowHeight + _rowBottomMargin;

  final ScrollController _scrollController = ScrollController();
  int _lastHandledScrollSeq = 0;
  int? _lastSyncedIndex;
  bool _hasCompletedInitialSync = false;
  bool _reordering = false;

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    _lastHandledScrollSeq = ref
        .read(shellNavigationProvider)
        .queueScrollRequestSeq;
  }

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  void _scrollToCurrentTrack({int? overrideIndex, required bool animate}) {
    final queue = ref.read(queueProvider);
    final idx = overrideIndex ?? queue.currentIndex;
    if (idx == null || idx < 0 || idx >= queue.totalCount) return;
    if (queue.itemAt(idx) == null) {
      unawaited(ref.read(queueProvider.notifier).prefetchAround(idx));
    }
    if (!_scrollController.hasClients) return;
    final viewport = _scrollController.position.viewportDimension;
    final target = ((idx * _rowExtent) + 38.0 - (viewport * 0.40)).clamp(
      0.0,
      _scrollController.position.maxScrollExtent,
    );
    if (!animate) {
      _scrollController.jumpTo(target);
      return;
    }
    _scrollController.animateTo(
      target,
      duration: const Duration(milliseconds: 320),
      curve: Curves.easeOutCubic,
    );
  }

  /// Computes occurrence-disambiguated stable keys (`q_<trackId>_<occ>`) ONLY over
  /// loaded items (O(loaded), stays O(1) even for 1M+ track queues) so swapping two rows
  /// NEVER destroys the active drag handle's State and enables true FLIP animations!
  (Map<int, String>, Map<String, int>) _buildStableLoadedKeys(
    Map<int, QueueItemDto> loadedItems,
  ) {
    final sortedIndices = loadedItems.keys.toList()..sort();
    final counts = <int, int>{};
    final indexToKey = <int, String>{};
    final keyToIndex = <String, int>{};
    for (final idx in sortedIndices) {
      final tid = loadedItems[idx]!.trackId;
      final occ = counts[tid] ?? 0;
      counts[tid] = occ + 1;
      final k = 'q_${tid}_$occ';
      indexToKey[idx] = k;
      keyToIndex[k] = idx;
    }
    return (indexToKey, keyToIndex);
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final queue = ref.watch(queueProvider);
    final l10n = ref.watch(windChimeL10nProvider);
    final shuffleLocked = ref.watch(
      uiPrefsProvider.select((s) => s.queueShuffleLocked),
    );
    final scrollSeq = ref.watch(
      shellNavigationProvider.select((s) => s.queueScrollRequestSeq),
    );
    final glass = WindChimeGlassTheme.of(context);
    final media = MediaQuery.of(context);
    final screenWidth = media.size.width;
    final contentWidth = (screenWidth * 0.90).clamp(280.0, 520.0);
    final sideMargin = ((screenWidth - contentWidth) * 0.5).clamp(
      12.0,
      double.infinity,
    );

    // Explicit jump from Player Title/Artist pill -> position immediately before/as page enters
    // so there is ZERO distracting vertical scroll animation during horizontal page slide!
    if (scrollSeq != _lastHandledScrollSeq) {
      _lastHandledScrollSeq = scrollSeq;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _scrollToCurrentTrack(animate: false);
      });
    }

    // Sync queue viewport ONLY when the playing track index actually changes:
    // - On initial mount or while off-screen on another tab: silent `jumpTo` (ZERO weird
    //   vertical sliding animation when switching back to Queue!).
    // - While user is actively viewing Queue and switches song: smooth easeOutCubic scroll.
    // - Switching back to Queue without changing songs keeps user's manual scroll untouched!
    if (queue.currentIndex != _lastSyncedIndex) {
      final isInitialMount = !_hasCompletedInitialSync;
      _lastSyncedIndex = queue.currentIndex;
      if (queue.currentIndex != null) {
        _hasCompletedInitialSync = true;
        if (!_reordering && (!isInitialMount || queue.currentIndex! > 0)) {
          final isViewingQueue =
              ref.read(shellNavigationProvider).activePage ==
              ShellPageIndex.queue;
          final shouldAnimate = !isInitialMount && isViewingQueue;
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) {
              _scrollToCurrentTrack(
                overrideIndex: queue.currentIndex,
                animate: shouldAnimate,
              );
            }
          });
        }
      }
    } else if (!_hasCompletedInitialSync) {
      _hasCompletedInitialSync = true;
    }

    final total = queue.totalCount;
    final displayIndex = queue.currentIndex != null && total > 0
        ? (queue.currentIndex! + 1).clamp(1, total)
        : 0;
    final (indexToKey, keyToIndex) = _buildStableLoadedKeys(queue.loadedItems);

    return Padding(
      padding: EdgeInsets.only(top: media.padding.top + 10),
      child: Stack(
        children: [
          // Scroll viewport aligned to original `slide.css:5` (`top: 25` = vertical midline of
          // the 50px header bar, `bottom: media.padding.bottom + 14` = lower rim of the Taskbar):
          // scrolled rows glide underneath the frosted header/taskbar and dissolve smoothly over
          // the 25px `WindChimeFeatherMask` edge at ALL blur levels (`0..50px`) without breaking
          // secondary frosted glass (`WindChimeViewportBlurredFill`)!
          Positioned.fill(
            top: 25,
            bottom: media.padding.bottom + 14,
            child: total == 0
                ? Center(
                    child: Text(
                      l10n.emptyQueuePrompt,
                      style: TextStyle(
                        fontSize: 14,
                        color: glass.foregroundMutedColor,
                      ),
                    ),
                  )
                : WindChimeGlassScrollbar(
                    controller: _scrollController,
                    rightInset: ((sideMargin - 12.0) * 0.5).clamp(2.5, 6.0),
                    topInset: 38,
                    bottomInset: 118,
                    thumbWidth: 12.0,
                    hitWidth: (sideMargin - 1.0).clamp(18.0, 26.0),
                    minThumbHeight: 50,
                    child: WindChimeFeatherMask(
                      preset: WindChimeFeatherPreset.vertical25,
                      child: CustomScrollView(
                        controller: _scrollController,
                        physics: _reordering
                            ? const NeverScrollableScrollPhysics()
                            : const BouncingScrollPhysics(
                                parent: AlwaysScrollableScrollPhysics(),
                              ),
                        slivers: [
                          SliverPadding(
                            padding: const EdgeInsets.only(
                              top: 38,
                              bottom: 132,
                            ),
                            sliver: SliverFixedExtentList(
                              itemExtent: _rowExtent,
                              delegate: SliverChildBuilderDelegate(
                                (context, index) {
                                  final item = queue.itemAt(index);
                                  if (item == null) {
                                    WidgetsBinding.instance
                                        .addPostFrameCallback((_) {
                                          if (mounted) {
                                            ref
                                                .read(queueProvider.notifier)
                                                .ensureIndexLoaded(index);
                                          }
                                        });
                                    return _QueuePlaceholderRow(
                                      key: ValueKey<String>('q_slot_$index'),
                                      horizontalPadding: sideMargin,
                                      label: l10n.loadingQueueItem,
                                    );
                                  }
                                  final isCurrent = queue.currentIndex == index;
                                  return _QueueItemRow(
                                    key: ValueKey<String>(
                                      indexToKey[index] ?? 'q_idx_$index',
                                    ),
                                    horizontalPadding: sideMargin,
                                    item: item,
                                    artistLabel: l10n.localizeArtist(
                                      item.artistDisplay,
                                    ),
                                    index: index,
                                    totalCount: total,
                                    isCurrent: isCurrent,
                                    onReorderActiveChanged: (active) {
                                      if (_reordering != active && mounted) {
                                        setState(() => _reordering = active);
                                      }
                                    },
                                    onTapPlay: () => unawaited(
                                      rust_pb.playQueueIndex(index: index),
                                    ),
                                    onRemove: () => unawaited(
                                      rust_pb.removeQueueItem(index: index),
                                    ),
                                    onSwapAdjacent: (fromIdx, targetIndex) {
                                      ref
                                          .read(queueProvider.notifier)
                                          .reorderOptimistic(
                                            fromIdx,
                                            targetIndex,
                                          );
                                      unawaited(
                                        rust_pb.reorderQueueItem(
                                          fromIndex: fromIdx,
                                          toIndex: targetIndex,
                                        ),
                                      );
                                    },
                                  );
                                },
                                childCount: total,
                                // Critical Flutter Sliver invariant: enables O(1) Element reuse
                                // across index swaps so active vertical drags NEVER break AND
                                // `didUpdateWidget` fires true 250ms FLIP animations on both rows!
                                findChildIndexCallback: (Key key) {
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

          // Top frosted header (`queue_show.css`: 90% × 50px, radius 12.5px, blur 10px)
          // Left: `播放列表` / `Playlist` + `current / total` (tap to locate current song);
          // Right: 50×50 one-click shuffle button (tap: shuffle once; long-press: lock auto-shuffle).
          Positioned(
            top: 0,
            left: sideMargin,
            right: sideMargin,
            child: Row(
              children: [
                Expanded(
                  child: WindChimeTactileButton(
                    useGlassContainer: true,
                    forceBackdropBlur: true,
                    width: double.infinity,
                    height: 50,
                    minTouchSize: 50,
                    borderRadius: BorderRadius.circular(12.5),
                    pressedScale: 0.96,
                    semanticLabel: l10n.locatePlayingTrack,
                    onTap: total > 0
                        ? () {
                            WindChimeHaptics.tap();
                            _scrollToCurrentTrack(animate: true);
                          }
                        : null,
                    builder: (_, _, _) => Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 18),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Text(
                            l10n.playlistHeaderTitle,
                            style: TextStyle(
                              fontSize: 15,
                              fontWeight: FontWeight.w700,
                              color: glass.foregroundStrongColor,
                            ),
                          ),
                          Text(
                            total == 0 ? '0 / 0' : '$displayIndex / $total',
                            style: TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w700,
                              color: glass.foregroundStrongColor,
                              fontFeatures: const [
                                FontFeature.tabularFigures(),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                WindChimeTactileButton(
                  key: const ValueKey<String>('queue_shuffle_button'),
                  useGlassContainer: true,
                  forceBackdropBlur: true,
                  width: 50,
                  height: 50,
                  minTouchSize: 50,
                  borderRadius: BorderRadius.circular(12.5),
                  pressedScale: 0.92,
                  isActive: shuffleLocked,
                  semanticLabel: shuffleLocked
                      ? l10n.shuffleLockedSemantic
                      : l10n.shuffleQueueSemantic,
                  onTap: () {
                    WindChimeHaptics.tap();
                    if (total > 1) {
                      unawaited(
                        rust_pb.shuffleQueue().catchError((_) => BigInt.zero),
                      );
                      ref
                          .read(toastProvider.notifier)
                          .show(l10n.queueShuffledToast);
                      if (_scrollController.hasClients) {
                        _scrollController.animateTo(
                          0,
                          duration: const Duration(milliseconds: 320),
                          curve: Curves.easeOutCubic,
                        );
                      }
                    } else {
                      ref
                          .read(toastProvider.notifier)
                          .show(l10n.queueShuffleInsufficientToast);
                    }
                  },
                  onLongPress: () {
                    WindChimeHaptics.heavy();
                    final next = !ref.read(uiPrefsProvider).queueShuffleLocked;
                    unawaited(
                      ref
                          .read(uiPrefsProvider.notifier)
                          .setQueueShuffleLock(next),
                    );
                    ref
                        .read(toastProvider.notifier)
                        .show(
                          next
                              ? l10n.shuffleLockEnabledToast
                              : l10n.shuffleLockDisabledToast,
                        );
                  },
                  builder: (_, fg, _) => DecoratedBox(
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(12.5),
                      border: shuffleLocked
                          ? Border.all(
                              color: glass.accentColor.withValues(alpha: 0.72),
                              width: 1.2,
                            )
                          : null,
                    ),
                    child: Center(
                      child: WindChimeIcon(
                        shuffleLocked
                            ? WindChimeIconData.shuffleLocked
                            : WindChimeIconData.playShuffle,
                        size: shuffleLocked ? 21 : 20,
                        color: fg,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _QueuePlaceholderRow extends StatelessWidget {
  const _QueuePlaceholderRow({
    super.key,
    required this.horizontalPadding,
    required this.label,
  });

  final double horizontalPadding;
  final String label;

  @override
  Widget build(BuildContext context) {
    final glass = WindChimeGlassTheme.of(context);
    return Padding(
      padding: EdgeInsets.fromLTRB(
        horizontalPadding,
        0,
        horizontalPadding,
        12.5,
      ),
      child: WindChimeGlassContainer(
        height: 50,
        borderRadius: BorderRadius.circular(25),
        padding: const EdgeInsets.symmetric(horizontal: 16),
        alignment: Alignment.centerLeft,
        child: Text(
          label,
          style: TextStyle(fontSize: 12, color: glass.foregroundMutedColor),
        ),
      ),
    );
  }
}

enum _HandleAxisLock { none, horizontalDelete, verticalReorder }

class _QueueItemRow extends StatefulWidget {
  const _QueueItemRow({
    super.key,
    required this.horizontalPadding,
    required this.item,
    required this.artistLabel,
    required this.index,
    required this.totalCount,
    required this.isCurrent,
    required this.onReorderActiveChanged,
    required this.onTapPlay,
    required this.onRemove,
    required this.onSwapAdjacent,
  });

  final double horizontalPadding;
  final QueueItemDto item;
  final String artistLabel;
  final int index;
  final int totalCount;
  final bool isCurrent;
  final ValueChanged<bool> onReorderActiveChanged;
  final VoidCallback onTapPlay;
  final VoidCallback onRemove;
  final void Function(int fromIndex, int targetIndex) onSwapAdjacent;

  @override
  State<_QueueItemRow> createState() => _QueueItemRowState();
}

class _QueueItemRowState extends State<_QueueItemRow>
    with SingleTickerProviderStateMixin {
  static const double _axisDeadzonePx = 8.0;
  static const double _deleteThresholdPx = 65.0;

  late final AnimationController _flipController;
  double _flipFromDy = 0.0;

  _HandleAxisLock _axisLock = _HandleAxisLock.none;
  Offset _dragOrigin = Offset.zero;
  double _slotAnchorY = 0.0;
  double _swipeLeftDx = 0.0;
  double _frozenTrashDx = 0.0;
  bool _trashVisible = false;
  bool _crossedDeleteThreshold = false;
  DateTime _lastSwapTime = DateTime.fromMillisecondsSinceEpoch(0);

  bool _rowPressed = false;
  Offset? _bodyPointerDownPos;
  bool _deletingOut = false;

  @override
  void initState() {
    super.initState();
    _flipController = AnimationController(
      vsync: this,
      duration: WindChimeMotion.medium, // Exact 250ms FLIP (`function.js:169`)
      value: 1.0,
    );
  }

  @override
  void didUpdateWidget(covariant _QueueItemRow oldWidget) {
    super.didUpdateWidget(oldWidget);
    // True 1:1 FLIP spring animation (`play_list/js/function.js:159-173`):
    // Whenever this row moves from `oldWidget.index` to `widget.index`, animate smoothly
    // from its previous vertical slot into its new slot over `250ms jelly`!
    if (oldWidget.index != widget.index && !_deletingOut) {
      final currentOffset = _currentFlipDy();
      final slotShift =
          (oldWidget.index - widget.index) * _WindChimeQueuePageState._rowExtent;
      _flipFromDy = currentOffset + slotShift;
      _flipController.forward(from: 0.0);
    }
  }

  double _currentFlipDy() {
    if (_flipController.isCompleted || _flipFromDy == 0.0) return 0.0;
    final t = WindChimeMotion.jelly.transform(_flipController.value);
    return _flipFromDy * (1.0 - t);
  }

  bool _handleTouchActive = false;

  @override
  void dispose() {
    if (_handleTouchActive) {
      widget.onReorderActiveChanged(false);
    }
    _flipController.dispose();
    super.dispose();
  }

  void _onHandlePointerDown(PointerDownEvent e) {
    // Lock outer list scrolling immediately upon touching the 2-dot handle
    // (1:1 `e.preventDefault()` in `play_list/js/event_listener.js:47`) so
    // `CustomScrollView` NEVER steals vertical reorder drags!
    _handleTouchActive = true;
    widget.onReorderActiveChanged(true);
    _dragOrigin = e.position;
    _slotAnchorY = e.position.dy;
    _axisLock = _HandleAxisLock.none;
    _swipeLeftDx = 0.0;
    _crossedDeleteThreshold = false;
  }

  void _onHandlePointerMove(PointerMoveEvent e) {
    final delta = e.position - _dragOrigin;
    if (_axisLock == _HandleAxisLock.none) {
      if (delta.distance < _axisDeadzonePx) return;
      final nextLock = delta.dx.abs() > delta.dy.abs()
          ? _HandleAxisLock.horizontalDelete
          : _HandleAxisLock.verticalReorder;
      if (nextLock == _HandleAxisLock.verticalReorder) {
        _slotAnchorY = e.position.dy;
      }
      setState(() {
        _axisLock = nextLock;
        if (nextLock == _HandleAxisLock.horizontalDelete) {
          _trashVisible = true;
        }
      });
    }

    if (_axisLock == _HandleAxisLock.horizontalDelete) {
      // Exact `play_list/js/function.js:94`: 1:1 leftward follow clamped <= 0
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
    } else if (_axisLock == _HandleAxisLock.verticalReorder) {
      final dyFromSlot = e.position.dy - _slotAnchorY;
      final now = DateTime.now();
      const double swapThreshold = _WindChimeQueuePageState._rowExtent * 0.58;
      if (dyFromSlot.abs() >= swapThreshold &&
          now.difference(_lastSwapTime).inMilliseconds >= 150) {
        final dir = dyFromSlot > 0 ? 1 : -1;
        final fromIdx = widget.index;
        final target = fromIdx + dir;
        if (target >= 0 && target < widget.totalCount) {
          _lastSwapTime = now;
          _slotAnchorY += dir * _WindChimeQueuePageState._rowExtent;
          WindChimeHaptics.tick();
          widget.onSwapAdjacent(fromIdx, target);
        }
      }
    }
  }

  Future<void> _onHandlePointerUp() async {
    if (_handleTouchActive) {
      _handleTouchActive = false;
      widget.onReorderActiveChanged(false);
    }

    final shouldDelete =
        _axisLock == _HandleAxisLock.horizontalDelete &&
        _swipeLeftDx.abs() >= _deleteThresholdPx;

    if (shouldDelete) {
      // Freeze trash bubble in place while fading out (`function.js:194-209`),
      // while row slides off left (`-120%`) and fades out!
      setState(() {
        _frozenTrashDx = _swipeLeftDx;
        _deletingOut = true;
        _trashVisible = false;
        _swipeLeftDx = -420.0;
      });
      await Future<void>.delayed(const Duration(milliseconds: 240));
      if (!mounted) return;
      widget.onRemove();
      return;
    }

    // Cancel: both row AND trash bubble spring-snap back right together (`300ms jelly`)!
    setState(() {
      _axisLock = _HandleAxisLock.none;
      _swipeLeftDx = 0.0;
      _trashVisible = false;
      _crossedDeleteThreshold = false;
    });
  }

  void _onBodyPointerDown(PointerDownEvent e) {
    final scrollPos = Scrollable.maybeOf(context)?.position;
    if (scrollPos != null && scrollPos.isScrollingNotifier.value) {
      _bodyPointerDownPos = null;
      return;
    }
    _bodyPointerDownPos = e.position;
    if (!_rowPressed) {
      setState(() => _rowPressed = true);
    }
  }

  void _onBodyPointerMove(PointerMoveEvent e) {
    if (_bodyPointerDownPos == null) return;
    if ((e.position - _bodyPointerDownPos!).distance > 8.0) {
      _bodyPointerDownPos = null;
      if (_rowPressed) {
        setState(() => _rowPressed = false);
      }
    }
  }

  void _clearBodyPress() {
    _bodyPointerDownPos = null;
    if (_rowPressed) {
      setState(() => _rowPressed = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final glass = WindChimeGlassTheme.of(context);
    final specs = formatAudioSpecLines(
      sampleRateHz: widget.item.sampleRateHz,
      bitDepth: widget.item.bitDepth,
      bitrateBps: widget.item.bitrateBps,
      badge: widget.item.qualityBadge,
    );
    final bool isDraggingHoriz =
        _axisLock == _HandleAxisLock.horizontalDelete && !_deletingOut;
    final bool isReorderingThis =
        _axisLock == _HandleAxisLock.verticalReorder;
    final double trashTx = _deletingOut ? _frozenTrashDx : _swipeLeftDx;

    return AnimatedBuilder(
      animation: _flipController,
      builder: (context, child) {
        final dy = _currentFlipDy();
        return dy == 0.0
            ? child!
            : Transform.translate(offset: Offset(0, dy), child: child);
      },
      child: Padding(
        padding: EdgeInsets.fromLTRB(
          widget.horizontalPadding,
          0,
          widget.horizontalPadding,
          12.5,
        ),
        child: Stack(
          clipBehavior: Clip.none,
          alignment: Alignment.centerLeft,
          children: [
            // Exact `play_list/js/function.js:36-63`: independent 50×50 circular glass trash
            // indicator at `right: -70` (20px gap behind row) following 1:1 with spring snap-back!
            Positioned(
              right: -70.0,
              top: 0,
              bottom: 0,
              child: IgnorePointer(
                child: AnimatedContainer(
                  duration: isDraggingHoriz
                      ? Duration.zero
                      : WindChimeMotion.standard,
                  curve: WindChimeMotion.jelly,
                  transform: Matrix4.translationValues(trashTx, 0, 0),
                  child: AnimatedOpacity(
                    opacity: _trashVisible ? 1.0 : 0.0,
                    duration: const Duration(milliseconds: 160),
                    curve: Curves.ease,
                    child: Center(
                      child: WindChimeGlassContainer(
                        width: 50,
                        height: 50,
                        borderRadius: BorderRadius.circular(25),
                        alignment: Alignment.center,
                        child: TweenAnimationBuilder<Color?>(
                          tween: ColorTween(
                            end: _crossedDeleteThreshold
                                ? glass.accentColor
                                : glass.foregroundColor,
                          ),
                          duration: WindChimeMotion.standard,
                          curve: Curves.ease,
                          builder: (_, color, _) => WindChimeIcon(
                            WindChimeIconData.trash,
                            size: 22,
                            color: color ?? glass.foregroundColor,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),

            // Sliding 50px pill row body (`slide.css`: radius 50px, 26×26 cover, 3-line specs, 2-dot handle)
            AnimatedContainer(
              duration: isDraggingHoriz
                  ? Duration.zero
                  : WindChimeMotion.standard,
              curve: _deletingOut ? Curves.ease : WindChimeMotion.jelly,
              transform: Matrix4.translationValues(_swipeLeftDx, 0, 0),
              child: AnimatedOpacity(
                opacity: _deletingOut ? 0.0 : 1.0,
                duration: const Duration(milliseconds: 220),
                child: AnimatedScale(
                  scale: _rowPressed
                      ? WindChimeMotion.scaleContainerPress
                      : (isReorderingThis ? 1.02 : 1.0),
                  duration: WindChimeMotion.medium,
                  curve: WindChimeMotion.jelly,
                  child: RepaintBoundary(
                    child: WindChimeGlassContainer(
                      height: 50,
                      borderRadius: BorderRadius.circular(25),
                      accentBorderColor: isReorderingThis
                          ? glass.accentColor.withValues(alpha: 0.65)
                          : null,
                      child: Row(
                        children: [
                          // Tappable track body: native `GestureDetector.onTap` prevents accidental
                          // playback on slow scroll or braking a fling; raw `Listener` drives 0ms scale!
                          Expanded(
                            child: Listener(
                              behavior: HitTestBehavior.translucent,
                              onPointerDown: _onBodyPointerDown,
                              onPointerMove: _onBodyPointerMove,
                              onPointerUp: (_) => _clearBodyPress(),
                              onPointerCancel: (_) => _clearBodyPress(),
                              child: GestureDetector(
                                behavior: HitTestBehavior.opaque,
                                onTap: () {
                                  if (_axisLock != _HandleAxisLock.none ||
                                      _deletingOut) {
                                    return;
                                  }
                                  widget.onTapPlay();
                                },
                                child: Padding(
                                  padding: const EdgeInsets.only(
                                    left: 12,
                                    right: 4,
                                  ),
                                  child: Row(
                                    children: [
                                      Container(
                                        decoration: BoxDecoration(
                                          borderRadius: BorderRadius.circular(
                                            6.5,
                                          ),
                                          boxShadow: WindChimeGlassTheme
                                              .coverThumbShadows,
                                        ),
                                        child: WindChimeCoverImage(
                                          coverPath: widget.item.thumbCoverPath,
                                          size: 26,
                                          borderRadius: BorderRadius.circular(
                                            6.5,
                                          ),
                                          cacheDimension: 96,
                                        ),
                                      ),
                                      const SizedBox(width: 10),
                                      Expanded(
                                        child: Column(
                                          mainAxisAlignment:
                                              MainAxisAlignment.center,
                                          crossAxisAlignment:
                                              CrossAxisAlignment.start,
                                          children: [
                                            WindChimeMarqueeText(
                                              text: widget.item.title,
                                              style: TextStyle(
                                                fontSize: 13,
                                                fontWeight: FontWeight.w700,
                                                height: 1.15,
                                                // Unified pure `active_color` (D13)!
                                                color: widget.isCurrent
                                                    ? glass.accentColor
                                                    : glass
                                                          .foregroundStrongColor,
                                              ),
                                            ),
                                            const SizedBox(height: 1),
                                            Text(
                                              widget.artistLabel,
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                              style: TextStyle(
                                                fontSize: 10,
                                                height: 1.15,
                                                color: glass.foregroundColor,
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                      const SizedBox(width: 6),
                                      // 3-line right-aligned neutral specs (`48khz / 24bit / 1668.5kbps`)
                                      if (widget.item.sampleRateHz > 0)
                                        Column(
                                          mainAxisAlignment:
                                              MainAxisAlignment.center,
                                          crossAxisAlignment:
                                              CrossAxisAlignment.end,
                                          children: [
                                            _specLine(specs.line1, glass),
                                            _specLine(specs.line2, glass),
                                            _specLine(specs.line3, glass),
                                          ],
                                        ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          ),

                          // Isolated 2-dot drag handle (original `play_list/js/ark_update.js`)
                          Listener(
                            behavior: HitTestBehavior.opaque,
                            onPointerDown: _onHandlePointerDown,
                            onPointerMove: _onHandlePointerMove,
                            onPointerUp: (_) => unawaited(_onHandlePointerUp()),
                            onPointerCancel: (_) =>
                                unawaited(_onHandlePointerUp()),
                            child: SizedBox(
                              width: 44,
                              height: 50,
                              child: Center(
                                child: WindChimeIcon(
                                  WindChimeIconData.dragHandle,
                                  size: 22,
                                  color: isReorderingThis
                                      ? glass.accentColor
                                      : glass.foregroundColor,
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _specLine(String text, WindChimeGlassTheme glass) {
    return Text(
      text,
      style: TextStyle(
        fontSize: 8.2,
        height: 1.15,
        fontWeight: FontWeight.w500,
        color: glass.foregroundColor,
        fontFeatures: const [FontFeature.tabularFigures()],
      ),
    );
  }
}
