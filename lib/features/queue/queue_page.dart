import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:windchime/app/shell/navigation_state.dart';
import 'package:windchime/app/state/windchime_state.dart';
import 'package:windchime/app/theme/windchime_glass_theme.dart';
import 'package:windchime/app/theme/windchime_motion.dart';
import 'package:windchime/app/widgets/ambient_cover_backdrop.dart';
import 'package:windchime/app/widgets/feather_mask.dart';
import 'package:windchime/app/widgets/glass_container.dart';
import 'package:windchime/app/widgets/marquee_text.dart';
import 'package:windchime/app/widgets/tactile_glass_button.dart';
import 'package:windchime/app/widgets/windchime_icons.dart';
import 'package:windchime/src/rust/api/commands/playback.dart' as rust_pb;
import 'package:windchime/src/rust/api/dto.dart';

/// Page 0: 1:1 Native Virtualized Play Queue reproducing `play_list/`:
///
/// - Top frosted header (`queue_show.css`): `90% × 50px`, `border-radius: 12.5px`,
///   `blur(10px)`, strictly centered `current / total` (NO left/right icons), clickable
///   to smoothly center the currently playing track!
/// - Auto-updates highlight & smooth-centers when switching songs from anywhere.
/// - Queue rows (`slide.css`): `50px` tall pill capsules (`radius 25`), `25×25` cover,
///   unified pure `active_color` title highlight, 3-line neutral right-aligned audio specs,
///   2-dot right drag handle with 8px axis lock:
///   - Horizontal left swipe: independent `50×50` circular glass trash button at `right: -70px`
///     (20px gap) follows 1:1 in lockstep, turns `active_color` + haptic at `>= 65px`, and
///     spring-snaps back right with the row on cancel (`300ms jelly`).
///   - Vertical drag: live swap reorder (`150ms` cooldown + haptic).
class WindChimeQueuePage extends ConsumerStatefulWidget {
  const WindChimeQueuePage({super.key});

  @override
  ConsumerState<WindChimeQueuePage> createState() => _WindChimeQueuePageState();
}

class _WindChimeQueuePageState extends ConsumerState<WindChimeQueuePage> {
  static const double _rowHeight = 50.0;
  static const double _rowBottomMargin = 12.5;
  static const double _rowExtent = _rowHeight + _rowBottomMargin;

  final ScrollController _scrollController = ScrollController();
  int _lastHandledScrollSeq = 0;
  int? _lastSyncedIndex;

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  void _scrollToCurrentTrack({int? overrideIndex}) {
    final queue = ref.read(queueProvider);
    final idx = overrideIndex ?? queue.currentIndex;
    if (idx == null || !_scrollController.hasClients) return;
    final viewport = _scrollController.position.viewportDimension;
    final target = ((idx * _rowExtent) + 12.0 - (viewport * 0.40)).clamp(
      0.0,
      _scrollController.position.maxScrollExtent,
    );
    _scrollController.animateTo(
      target,
      duration: WindChimeMotion.standard,
      curve: WindChimeMotion.jelly,
    );
  }

  @override
  Widget build(BuildContext context) {
    final queue = ref.watch(queueProvider);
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

    if (scrollSeq != _lastHandledScrollSeq) {
      _lastHandledScrollSeq = scrollSeq;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _scrollToCurrentTrack();
      });
    } else if (queue.currentIndex != _lastSyncedIndex) {
      _lastSyncedIndex = queue.currentIndex;
      if (queue.currentIndex != null && queue.items.isNotEmpty) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _scrollToCurrentTrack(overrideIndex: queue.currentIndex);
        });
      }
    }

    final total = queue.items.length;
    final displayIndex = queue.currentIndex != null && total > 0
        ? (queue.currentIndex! + 1).clamp(1, total)
        : 0;

    return Padding(
      padding: EdgeInsets.only(top: media.padding.top + 10),
      child: Stack(
        children: [
          // Full-width scroll viewport below the 50px top counter bar with clean breathing gap
          // and vertical edge feathering so scrolled items never touch the header!
          Positioned.fill(
            top: 58,
            child: total == 0
                ? Center(
                    child: Text(
                      '队列里还没有歌曲，去曲库挑一首吧 ~',
                      style: TextStyle(
                        fontSize: 14,
                        color: glass.foregroundMutedColor,
                      ),
                    ),
                  )
                : WindChimeFeatherMask(
                    preset: WindChimeFeatherPreset.vertical25,
                    child: CustomScrollView(
                      controller: _scrollController,
                      physics: const BouncingScrollPhysics(
                        parent: AlwaysScrollableScrollPhysics(),
                      ),
                      slivers: [
                        SliverPadding(
                          padding: EdgeInsets.only(
                            top: 12,
                            bottom: media.padding.bottom + 145,
                          ),
                          sliver: SliverFixedExtentList.builder(
                          itemExtent: _rowExtent,
                          itemCount: total,
                          itemBuilder: (context, index) {
                            final item = queue.items[index];
                            final isCurrent = queue.currentIndex == index;
                            return Padding(
                              padding: EdgeInsets.symmetric(
                                horizontal: sideMargin,
                              ),
                              child: _QueueItemRow(
                                key: ValueKey<String>(
                                  'q_${item.trackId}_$index',
                                ),
                                item: item,
                                index: index,
                                totalCount: total,
                                isCurrent: isCurrent,
                                onTapPlay: () => unawaited(
                                  rust_pb.playQueueIndex(index: index),
                                ),
                                onRemove: () => unawaited(
                                  rust_pb.removeQueueItem(index: index),
                                ),
                                onSwapAdjacent: (targetIndex) {
                                  ref
                                      .read(queueProvider.notifier)
                                      .reorderOptimistic(index, targetIndex);
                                  unawaited(
                                    rust_pb.reorderQueueItem(
                                      fromIndex: index,
                                      toIndex: targetIndex,
                                    ),
                                  );
                                },
                              ),
                            );
                          },
                        ),
                      ),
                    ],
                  ),
                ),
          ),

          // Top frosted counter bar (`queue_show.css`: 90% × 50px, radius 12.5px, blur 10px)
          // Pure centered `current / total` (NO icons); tapping smoothly locates playing song!
          Positioned(
            top: 0,
            left: sideMargin,
            right: sideMargin,
            child: WindChimeTactileButton(
              useGlassContainer: true,
              forceBackdropBlur: true,
              width: contentWidth,
              height: 50,
              minTouchSize: 50,
              borderRadius: BorderRadius.circular(12.5),
              pressedScale: 0.96,
              semanticLabel: '定位当前播放歌曲',
              onTap: total > 0
                  ? () {
                      HapticFeedback.selectionClick();
                      _scrollToCurrentTrack();
                    }
                  : null,
              builder: (_, _, _) => Text(
                total == 0 ? '0 / 0' : '$displayIndex / $total',
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
                  color: glass.foregroundStrongColor,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

enum _HandleAxisLock { none, horizontalDelete, verticalReorder }

class _QueueItemRow extends StatefulWidget {
  const _QueueItemRow({
    super.key,
    required this.item,
    required this.index,
    required this.totalCount,
    required this.isCurrent,
    required this.onTapPlay,
    required this.onRemove,
    required this.onSwapAdjacent,
  });

  final QueueItemDto item;
  final int index;
  final int totalCount;
  final bool isCurrent;
  final VoidCallback onTapPlay;
  final VoidCallback onRemove;
  final ValueChanged<int> onSwapAdjacent;

  @override
  State<_QueueItemRow> createState() => _QueueItemRowState();
}

class _QueueItemRowState extends State<_QueueItemRow> {
  static const double _axisDeadzonePx = 8.0;
  static const double _deleteThresholdPx = 65.0;

  _HandleAxisLock _axisLock = _HandleAxisLock.none;
  Offset _dragOrigin = Offset.zero;
  double _swipeLeftDx = 0.0;
  double _frozenTrashDx = 0.0;
  bool _trashVisible = false;
  bool _crossedDeleteThreshold = false;
  double _verticalAccumDy = 0.0;
  DateTime _lastSwapTime = DateTime.fromMillisecondsSinceEpoch(0);
  bool _rowPressed = false;
  bool _deletingOut = false;

  void _onHandlePointerDown(PointerDownEvent e) {
    _dragOrigin = e.position;
    _axisLock = _HandleAxisLock.none;
    _swipeLeftDx = 0.0;
    _crossedDeleteThreshold = false;
    _verticalAccumDy = 0.0;
  }

  void _onHandlePointerMove(PointerMoveEvent e) {
    final delta = e.position - _dragOrigin;
    if (_axisLock == _HandleAxisLock.none) {
      if (delta.distance < _axisDeadzonePx) return;
      final nextLock = delta.dx.abs() > delta.dy.abs()
          ? _HandleAxisLock.horizontalDelete
          : _HandleAxisLock.verticalReorder;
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
        HapticFeedback.mediumImpact();
        _crossedDeleteThreshold = crossed;
      }
      setState(() {
        _swipeLeftDx = clamped;
        _trashVisible = true;
      });
    } else if (_axisLock == _HandleAxisLock.verticalReorder) {
      _verticalAccumDy += e.delta.dy;
      final now = DateTime.now();
      if (_verticalAccumDy.abs() >= 42.0 &&
          now.difference(_lastSwapTime).inMilliseconds >= 150) {
        final dir = _verticalAccumDy > 0 ? 1 : -1;
        final target = widget.index + dir;
        if (target >= 0 && target < widget.totalCount) {
          _lastSwapTime = now;
          _verticalAccumDy = 0.0;
          HapticFeedback.selectionClick();
          widget.onSwapAdjacent(target);
        }
      }
    }
  }

  Future<void> _onHandlePointerUp() async {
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
      widget.onRemove();
      return;
    }

    // Cancel: both row AND trash bubble spring-snap back right together (`300ms jelly`)!
    setState(() {
      _axisLock = _HandleAxisLock.none;
      _swipeLeftDx = 0.0;
      _trashVisible = false;
      _crossedDeleteThreshold = false;
      _verticalAccumDy = 0.0;
    });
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
    final double trashTx = _deletingOut ? _frozenTrashDx : _swipeLeftDx;

    return Padding(
      padding: const EdgeInsets.only(bottom: 12.5),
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

          // Sliding 50px pill row body (`slide.css`: radius 50px, 25×25 cover, 3-line specs, 2-dot handle)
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
                    : (_axisLock == _HandleAxisLock.verticalReorder
                          ? 1.02
                          : 1.0),
                duration: WindChimeMotion.medium,
                curve: WindChimeMotion.jelly,
                child: RepaintBoundary(
                  child: WindChimeGlassContainer(
                    height: 50,
                    borderRadius: BorderRadius.circular(25),
                    child: Row(
                      children: [
                        // Tappable track body (isolated from 2-dot drag handle!)
                        Expanded(
                          child: Listener(
                            behavior: HitTestBehavior.opaque,
                            onPointerDown: (_) =>
                                setState(() => _rowPressed = true),
                            onPointerUp: (_) {
                              setState(() => _rowPressed = false);
                              widget.onTapPlay();
                            },
                            onPointerCancel: (_) =>
                                setState(() => _rowPressed = false),
                            child: Padding(
                              padding: const EdgeInsets.only(left: 12, right: 4),
                              child: Row(
                                children: [
                                  Container(
                                    decoration: BoxDecoration(
                                      borderRadius: BorderRadius.circular(6.5),
                                      boxShadow:
                                          WindChimeGlassTheme.coverThumbShadows,
                                    ),
                                    child: WindChimeCoverImage(
                                      coverPath: widget.item.thumbCoverPath,
                                      size: 26,
                                      borderRadius: BorderRadius.circular(6.5),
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
                                                : glass.foregroundStrongColor,
                                          ),
                                        ),
                                        const SizedBox(height: 1),
                                        Text(
                                          widget.item.artistDisplay,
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
                                      crossAxisAlignment: CrossAxisAlignment.end,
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
                                color: glass.foregroundColor,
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
