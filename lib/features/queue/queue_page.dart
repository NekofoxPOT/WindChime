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
import 'package:windchime/src/rust/api/commands/playback.dart' as rust_pb;
import 'package:windchime/src/rust/api/dto.dart';

/// Page 0: Virtualized Play Queue with Single-Handle 8px Axis-Disambiguation Gesture
/// (left swipe >= 65px haptic trash delete / vertical drag FLIP reorder, doc/03 §2.3).
class WindChimeQueuePage extends ConsumerStatefulWidget {
  const WindChimeQueuePage({super.key});

  @override
  ConsumerState<WindChimeQueuePage> createState() => _WindChimeQueuePageState();
}

class _WindChimeQueuePageState extends ConsumerState<WindChimeQueuePage> {
  static const double _rowExtent = 62.0;
  final ScrollController _scrollController = ScrollController();
  int _lastHandledScrollSeq = 0;

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  void _scrollToCurrentTrack() {
    final queue = ref.read(queueProvider);
    final idx = queue.currentIndex;
    if (idx == null || !_scrollController.hasClients) return;
    final viewport = _scrollController.position.viewportDimension;
    final target = ((idx * _rowExtent) - (viewport * 0.4)).clamp(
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
    final nav = ref.watch(shellNavigationProvider);
    final glass = WindChimeGlassTheme.of(context);
    final media = MediaQuery.of(context);
    final contentWidth = (media.size.width * 0.90).clamp(280.0, 520.0);

    if (nav.queueScrollRequestSeq != _lastHandledScrollSeq) {
      _lastHandledScrollSeq = nav.queueScrollRequestSeq;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _scrollToCurrentTrack();
      });
    }

    final total = queue.items.length;
    final displayIndex = queue.currentIndex != null && total > 0
        ? (queue.currentIndex! + 1).clamp(1, total)
        : 0;

    return Padding(
      padding: EdgeInsets.only(top: media.padding.top + 12),
      child: Center(
        child: SizedBox(
          width: contentWidth,
          child: Column(
            children: [
              // Top frosted counter bar (`queue_show`)
              WindChimeGlassContainer(
                forceBackdropBlur: true,
                backdropSigma: 12,
                height: 46,
                borderRadius: BorderRadius.circular(23),
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Row(
                  children: [
                    Icon(
                      Icons.queue_music_rounded,
                      size: 19,
                      color: glass.accentColor,
                    ),
                    const SizedBox(width: 8),
                    Text(
                      '播放队列',
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w700,
                        color: glass.foregroundStrongColor,
                      ),
                    ),
                    const Spacer(),
                    Text(
                      total == 0 ? '空空如也' : '$displayIndex / $total',
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w700,
                        color: glass.foregroundColor,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                    if (total > 0) ...[
                      const SizedBox(width: 8),
                      WindChimeTactileButton(
                        minTouchSize: 36,
                        pressedScale: WindChimeMotion.scaleIconPress,
                        semanticLabel: '定位当前播放',
                        onTap: _scrollToCurrentTrack,
                        builder: (_, fg, _) => Icon(
                          Icons.my_location_rounded,
                          size: 18,
                          color: fg,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(height: 10),
              Expanded(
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
                                top: 6,
                                bottom: media.padding.bottom + 140,
                              ),
                              sliver: SliverFixedExtentList.builder(
                                itemExtent: _rowExtent,
                                itemCount: total,
                                itemBuilder: (context, index) {
                                  final item = queue.items[index];
                                  final isCurrent = queue.currentIndex == index;
                                  return _QueueItemRow(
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
                                  );
                                },
                              ),
                            ),
                          ],
                        ),
                      ),
              ),
            ],
          ),
        ),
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
      // Exact 8px axis disambiguation (doc/03 §2.3)
      setState(() {
        _axisLock = delta.dx.abs() > delta.dy.abs()
            ? _HandleAxisLock.horizontalDelete
            : _HandleAxisLock.verticalReorder;
      });
    }

    if (_axisLock == _HandleAxisLock.horizontalDelete) {
      final clamped = delta.dx.clamp(-110.0, 0.0);
      final crossed = clamped.abs() >= _deleteThresholdPx;
      if (crossed != _crossedDeleteThreshold) {
        // Tactile confirmation at exact 65px delete threshold (doc/03 §2.3 & B6)
        HapticFeedback.mediumImpact();
        _crossedDeleteThreshold = crossed;
      }
      setState(() => _swipeLeftDx = clamped);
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
      setState(() {
        _deletingOut = true;
        _swipeLeftDx = -400.0;
      });
      await Future<void>.delayed(const Duration(milliseconds: 220));
      widget.onRemove();
      return;
    }

    setState(() {
      _axisLock = _HandleAxisLock.none;
      _swipeLeftDx = 0.0;
      _crossedDeleteThreshold = false;
      _verticalAccumDy = 0.0;
    });
  }

  @override
  Widget build(BuildContext context) {
    final glass = WindChimeGlassTheme.of(context);
    final trashProgress = (_swipeLeftDx.abs() / _deleteThresholdPx).clamp(
      0.0,
      1.0,
    );

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Stack(
        alignment: Alignment.centerRight,
        children: [
          // Circular 50×50 liquid-glass trash icon emerging on left swipe
          if (_swipeLeftDx < -4)
            Opacity(
              opacity: trashProgress,
              child: Transform.scale(
                scale: 0.7 + 0.3 * trashProgress,
                child: WindChimeGlassContainer(
                  width: 48,
                  height: 48,
                  borderRadius: BorderRadius.circular(24),
                  accentBorderColor: _crossedDeleteThreshold
                      ? glass.accentColor
                      : null,
                  child: Center(
                    child: Icon(
                      Icons.delete_outline_rounded,
                      size: 22,
                      color: _crossedDeleteThreshold
                          ? glass.accentColor
                          : glass.foregroundStrongColor,
                    ),
                  ),
                ),
              ),
            ),

          // Sliding glass row body
          AnimatedContainer(
            duration: _axisLock == _HandleAxisLock.horizontalDelete && !_deletingOut
                ? Duration.zero
                : WindChimeMotion.medium,
            curve: WindChimeMotion.jelly,
            transform: Matrix4.translationValues(_swipeLeftDx, 0, 0),
            child: AnimatedOpacity(
              opacity: _deletingOut ? 0.0 : 1.0,
              duration: const Duration(milliseconds: 200),
              child: AnimatedScale(
                scale: _rowPressed
                    ? WindChimeMotion.scaleContainerPress
                    : (_axisLock == _HandleAxisLock.verticalReorder
                          ? 1.03
                          : 1.0),
                duration: WindChimeMotion.fast,
                curve: WindChimeMotion.snappyPress,
                child: WindChimeGlassContainer(
                  height: 54,
                  borderRadius: BorderRadius.circular(22),
                  accentBorderColor: widget.isCurrent
                      ? glass.accentColor.withValues(alpha: 0.75)
                      : null,
                  surfaceTint: widget.isCurrent
                      ? glass.accentColor.withValues(alpha: 0.14)
                      : null,
                  child: Row(
                    children: [
                      // Tappable track body (isolated from drag handle!)
                      Expanded(
                        child: GestureDetector(
                          behavior: HitTestBehavior.opaque,
                          onTapDown: (_) => setState(() => _rowPressed = true),
                          onTapUp: (_) => setState(() => _rowPressed = false),
                          onTapCancel: () => setState(() => _rowPressed = false),
                          onTap: widget.onTapPlay,
                          child: Padding(
                            padding: const EdgeInsets.only(left: 8, right: 6),
                            child: Row(
                              children: [
                                WindChimeCoverImage(
                                  coverPath: widget.item.thumbCoverPath,
                                  size: 38,
                                  borderRadius: BorderRadius.circular(10),
                                  cacheDimension: 96,
                                ),
                                const SizedBox(width: 10),
                                Expanded(
                                  child: Column(
                                    mainAxisAlignment: MainAxisAlignment.center,
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      WindChimeMarqueeText(
                                        text: widget.item.title,
                                        style: TextStyle(
                                          fontSize: 13,
                                          fontWeight: FontWeight.w700,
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
                                          fontSize: 11,
                                          color: glass.foregroundMutedColor,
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

                      // Isolated 48×48 right double-dot single handle (blocks parent row scale!)
                      Listener(
                        behavior: HitTestBehavior.opaque,
                        onPointerDown: _onHandlePointerDown,
                        onPointerMove: _onHandlePointerMove,
                        onPointerUp: (_) => unawaited(_onHandlePointerUp()),
                        onPointerCancel: (_) => unawaited(_onHandlePointerUp()),
                        child: SizedBox(
                          width: 48,
                          height: 48,
                          child: Center(
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                _dot(glass.foregroundMutedColor),
                                const SizedBox(height: 4),
                                _dot(glass.foregroundMutedColor),
                              ],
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
        ],
      ),
    );
  }

  Widget _dot(Color color) {
    return Container(
      width: 4.5,
      height: 4.5,
      decoration: BoxDecoration(color: color, shape: BoxShape.circle),
    );
  }
}
