import 'dart:async';
import 'dart:math' as math;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:windchime/core/l10n/windchime_l10n.dart';
import 'package:windchime/core/platform/windchime_haptics.dart';
import 'package:windchime/core/state/windchime_state.dart';
import 'package:windchime/src/rust/api/commands/playback.dart' as rust_pb;
import 'package:windchime/src/rust/api/dto.dart';
import 'package:windchime/ui/agile_ui/agile_ui_theme.dart';

/// Page 0 (`播放列表` / Queue) for `agile_ui` (灵动), faithfully matching
/// `angle_ui/index.html` & `js/queue.js`:
///
/// - Bold `26px` header with track count (`N 首`), locate & shuffle controls.
/// - `60px` rows with numeric index, title/artist, 6-dot drag reorder handle, and trash delete.
/// - Active track highlights index & title in user `accentColor`.
class AgileQueuePage extends ConsumerStatefulWidget {
  const AgileQueuePage({super.key, required this.onOpenPlayer});

  final VoidCallback onOpenPlayer;

  @override
  ConsumerState<AgileQueuePage> createState() => _AgileQueuePageState();
}

class _AgileQueuePageState extends ConsumerState<AgileQueuePage>
    with AutomaticKeepAliveClientMixin {
  static const double _rowExtent = 60.0;
  final ScrollController _scrollController = ScrollController();

  @override
  bool get wantKeepAlive => true;

  @override
  void dispose() {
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
        duration: const Duration(milliseconds: 240),
        curve: Curves.easeOutCubic,
      ),
    );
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

    return ColoredBox(
      color: AgileUiColors.bg,
      child: Column(
        children: [
          // Exact `.page_header`: `padding: (safe_top + 8) 16 6 22`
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
                GestureDetector(
                  onLongPress: () => unawaited(_shuffleLongPress(l10n)),
                  child: AgileIconButton(
                    icon: shuffleLocked
                        ? Icons.shuffle_on_rounded
                        : Icons.shuffle_rounded,
                    iconSize: 21,
                    color: shuffleLocked ? accent : AgileUiColors.text,
                    semanticLabel: shuffleLocked
                        ? l10n.shuffleLockedSemantic
                        : l10n.shuffleQueueSemantic,
                    onTap: () => unawaited(_shuffleTap(l10n)),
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
                : ReorderableListView.builder(
                    scrollController: _scrollController,
                    buildDefaultDragHandles: false,
                    padding: EdgeInsets.fromLTRB(14, 4, 14, bottomPad),
                    itemExtent: _rowExtent,
                    itemCount: queue.totalCount,
                    proxyDecorator: (child, index, anim) => Material(
                      color: AgileUiColors.surfaceActive,
                      borderRadius: BorderRadius.circular(12),
                      child: child,
                    ),
                    onReorderItem: (oldIdx, newIdx) {
                      if (oldIdx == newIdx) return;
                      WindChimeHaptics.tick();
                      ref
                          .read(queueProvider.notifier)
                          .reorderOptimistic(oldIdx, newIdx);
                      unawaited(
                        rust_pb.reorderQueueItem(
                          fromIndex: oldIdx,
                          toIndex: newIdx,
                        ),
                      );
                    },
                    itemBuilder: (context, index) {
                      final item = queue.loadedItems[index];
                      if (item == null) {
                        WidgetsBinding.instance.addPostFrameCallback((_) {
                          if (mounted) {
                            ref
                                .read(queueProvider.notifier)
                                .ensureIndexLoaded(index);
                          }
                        });
                        return SizedBox(
                          key: ValueKey<String>('agile_q_loading_$index'),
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
                      final isCurrent = queue.currentIndex == index;
                      return _AgileQueueRow(
                        key: ValueKey<String>(
                          'agile_q_${item.trackId}_$index',
                        ),
                        index: index,
                        item: item,
                        isCurrent: isCurrent,
                        accent: accent,
                        l10n: l10n,
                        onTap: () {
                          WindChimeHaptics.tap();
                          unawaited(rust_pb.playQueueIndex(index: index));
                        },
                        onDelete: () {
                          WindChimeHaptics.tap();
                          unawaited(rust_pb.removeQueueItem(index: index));
                        },
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }
}

class _AgileQueueRow extends StatelessWidget {
  const _AgileQueueRow({
    super.key,
    required this.index,
    required this.item,
    required this.isCurrent,
    required this.accent,
    required this.l10n,
    required this.onTap,
    required this.onDelete,
  });

  final int index;
  final QueueItemDto item;
  final bool isCurrent;
  final Color accent;
  final WindChimeL10n l10n;
  final VoidCallback onTap;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      borderRadius: BorderRadius.circular(12),
      splashColor: AgileUiColors.surface,
      highlightColor: AgileUiColors.surface,
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6),
        child: Row(
          children: [
            SizedBox(
              width: 24,
              child: Text(
                '${index + 1}',
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 12,
                  color: isCurrent ? accent : AgileUiColors.textSub,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    item.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w500,
                      color: isCurrent ? accent : AgileUiColors.text,
                    ),
                  ),
                  const SizedBox(height: 3),
                  Text(
                    l10n.localizeArtist(item.artistDisplay),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 11,
                      color: AgileUiColors.textSub,
                    ),
                  ),
                ],
              ),
            ),
            ReorderableDragStartListener(
              index: index,
              child: const SizedBox(
                width: 34,
                height: 34,
                child: Center(
                  child: Icon(
                    Icons.drag_indicator_rounded,
                    size: 18,
                    color: AgileUiColors.textSub,
                  ),
                ),
              ),
            ),
            AgileIconButton(
              size: 34,
              iconSize: 18,
              color: AgileUiColors.textSub,
              icon: Icons.delete_outline_rounded,
              onTap: onDelete,
            ),
          ],
        ),
      ),
    );
  }
}
