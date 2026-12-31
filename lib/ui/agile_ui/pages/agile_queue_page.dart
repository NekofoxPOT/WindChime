import 'dart:async';
import 'dart:math' as math;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:windchime/core/l10n/windchime_l10n.dart';
import 'package:windchime/core/platform/windchime_haptics.dart';
import 'package:windchime/core/state/windchime_state.dart';
import 'package:windchime/core/utils/windchime_formatters.dart';
import 'package:windchime/src/rust/api/commands/playback.dart' as rust_pb;
import 'package:windchime/src/rust/api/dto.dart';
import 'package:windchime/ui/agile_ui/agile_ui_theme.dart';
import 'package:windchime/ui/agile_ui/widgets/agile_spring_physics_list.dart';
import 'package:windchime/ui/shared/windchime_icons.dart';

/// Page 0 (`播放列表` / Queue) for `agile_ui` (灵动):
///
/// Built on [AgileSpringPhysicsList] combining the finalized cohesive anchor-based
/// spring physics with Agile's borderless clean rows and Fluid's vertical 2-dot (`:`)
/// dual-axis handle:
/// - **Borderless minimal rows**: zero card background plate or wrapper ring at rest.
/// - **Anchor-based cohesive spring scroll**: dragging any song row vertically scrolls
///   with `dist=0` 1:1 tracking (no extra highlight) while neighbors lag smoothly
///   (`lag=0.08, max=24px, k=210, c=21, m=0.6`).
/// - **Right 2-dot (`:`) handle dual-axis interaction**:
///   - Drag up/down: lifts row (`scale 1.03`), swaps slots smoothly with edge auto-scroll.
///   - Drag left: progressively tints row crimson while a circular animated trash can
///     slides in with its lid opening (`0° -> 42°`); crossing threshold deletes and
///     springs remaining rows below upward seamlessly.
class AgileQueuePage extends ConsumerStatefulWidget {
  const AgileQueuePage({super.key, required this.onOpenPlayer});

  final VoidCallback onOpenPlayer;

  @override
  ConsumerState<AgileQueuePage> createState() => _AgileQueuePageState();
}

class _AgileQueuePageState extends ConsumerState<AgileQueuePage>
    with AutomaticKeepAliveClientMixin {
  final AgileSpringPhysicsListController _listController =
      AgileSpringPhysicsListController();

  @override
  bool get wantKeepAlive => true;

  void _scrollToCurrent() {
    final idx = ref.read(queueProvider).currentIndex;
    if (idx == null || idx < 0) return;
    _listController.scrollToIndex(idx);
  }

  /// Bijective keys even when duplicate `trackId`s appear in the queue.
  Map<int, String> _buildStableLoadedKeys(Map<int, QueueItemDto> loadedItems) {
    final sorted = loadedItems.keys.toList()..sort();
    final counts = <int, int>{};
    final indexToKey = <int, String>{};
    for (final idx in sorted) {
      final tid = loadedItems[idx]!.trackId;
      final occ = counts[tid] ?? 0;
      counts[tid] = occ + 1;
      indexToKey[idx] = 'aq_${tid}_$occ';
    }
    return indexToKey;
  }

  String _qualityTagFor(QueueItemDto item) {
    if (item.qualityBadge == QualityBadgeDto.dsd) {
      if (item.sampleRateHz >= 11_000_000) return 'DSD256';
      if (item.sampleRateHz >= 5_600_000) return 'DSD128';
      return 'DSD64';
    }
    if (item.qualityBadge == QualityBadgeDto.hiRes) return 'Hi-Res';
    if (item.bitDepth >= 24) return '24bit';
    if (item.bitrateBps >= 600_000) return 'SQ';
    if (item.bitrateBps > 0) return '${(item.bitrateBps / 1000).round()}k';
    return '';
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
    final bottomPad = media.padding.bottom + 78.0 + 24.0;
    final indexToKey = _buildStableLoadedKeys(queue.loadedItems);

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
            child: AgileSpringPhysicsList(
              controller: _listController,
              itemCount: queue.totalCount,
              keyForIndex: (i) => indexToKey[i] ?? 'aq_idx_$i',
              swipeDeleteTrigger: AgileSwipeDeleteTrigger.handleOnly,
              swipeDeleteVisual: AgileSwipeDeleteVisual.openingTrashBadge,
              itemHeight: 62.0,
              itemGap: 4.0,
              topPadding: 4.0,
              bottomPadding: bottomPad,
              horizontalPadding: 14.0,
              emptyBuilder: (_) => Center(
                child: Text(
                  l10n.isEn ? 'Queue is empty' : '播放列表为空',
                  style: const TextStyle(
                    fontSize: 13,
                    color: AgileUiColors.textSub,
                  ),
                ),
              ),
              onEnsureIndexLoaded: (index) {
                if (!queue.loadedItems.containsKey(index)) {
                  WidgetsBinding.instance.addPostFrameCallback((_) {
                    if (mounted) {
                      ref.read(queueProvider.notifier).ensureIndexLoaded(index);
                    }
                  });
                }
              },
              onTapItem: (index) {
                if (!queue.loadedItems.containsKey(index)) return;
                WindChimeHaptics.tap();
                unawaited(
                  Future<void>.sync(
                    () => rust_pb.playQueueIndex(index: index),
                  ).catchError((_) {}),
                );
              },
              onReorderAdjacent: (fromIdx, toIdx) {
                ref
                    .read(queueProvider.notifier)
                    .reorderOptimistic(fromIdx, toIdx);
                unawaited(
                  Future<void>.sync(
                    () => rust_pb.reorderQueueItem(
                      fromIndex: fromIdx,
                      toIndex: toIdx,
                    ),
                  ).catchError((_) {}),
                );
              },
              onRemoveItem: (index) {
                ref.read(queueProvider.notifier).removeOptimistic(index);
                unawaited(
                  Future<void>.sync(
                    () => rust_pb.removeQueueItem(index: index),
                  ).catchError((_) {}),
                );
              },
              itemBuilder: (
                context,
                index,
                itemKey,
                isDragging,
                isSwiping,
                deleteProgressListenable,
              ) {
                final item = queue.loadedItems[index];
                if (item == null) {
                  return Center(
                    child: Text(
                      l10n.loadingQueueItem,
                      style: const TextStyle(
                        fontSize: 12,
                        color: AgileUiColors.textSub,
                      ),
                    ),
                  );
                }

                final bool isCurrent = queue.currentIndex == index;
                final String tag = _qualityTagFor(item);
                final String durStr = formatDurationMs(
                  item.durationMs.toInt(),
                );

                return ValueListenableBuilder<double>(
                  valueListenable: deleteProgressListenable,
                  builder: (context, deleteProgress, _) {
                    final bool highDeleteTint = deleteProgress > 0.35;
                    return AnimatedContainer(
                      key: ValueKey<String>('agile_q_card_$index'),
                      duration: const Duration(milliseconds: 140),
                      curve: Curves.easeOut,
                      // Borderless & background-free at rest; currently playing track gets a
                      // crisp theme-colored ring; soft lifted surface ONLY while dragging to reorder!
                      decoration: BoxDecoration(
                        color: isDragging
                            ? AgileUiColors.surfaceActive
                            : Colors.transparent,
                        borderRadius: BorderRadius.circular(14),
                        border: (isCurrent && !highDeleteTint)
                            ? Border.all(
                                color: accent.withValues(alpha: 0.84),
                                width: 1.35,
                              )
                            : null,
                        boxShadow: isDragging
                            ? const [
                                BoxShadow(
                                  color: Color.fromRGBO(0, 0, 0, 0.56),
                                  offset: Offset(0, 12),
                                  blurRadius: 24,
                                ),
                              ]
                            : (isCurrent && !highDeleteTint
                                  ? [
                                      BoxShadow(
                                        color: accent.withValues(alpha: 0.14),
                                        blurRadius: 10,
                                        spreadRadius: 0,
                                      ),
                                    ]
                                  : null),
                      ),
                      child: Row(
                        children: [
                          const SizedBox(width: 8),
                          // Rounded-rectangle album art (`42×42`, radius `9`)
                          AgileCoverBox(
                            coverPath: item.thumbCoverPath,
                            size: 42,
                            borderRadius: 9,
                            cacheWidth: 96,
                            placeholderIconSize: 18,
                          ),
                          const SizedBox(width: 12),
                          // Title + Artist / Quality Tag / Duration metadata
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
                                    color: highDeleteTint
                                        ? Colors.white
                                        : (isCurrent
                                              ? accent
                                              : AgileUiColors.text),
                                  ),
                                ),
                                const SizedBox(height: 3),
                                Row(
                                  children: [
                                    Flexible(
                                      child: Text(
                                        l10n.localizeArtist(item.artistDisplay),
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          fontSize: 11.5,
                                          color: highDeleteTint
                                              ? Colors.white.withValues(
                                                  alpha: 0.84,
                                                )
                                              : AgileUiColors.textSub,
                                        ),
                                      ),
                                    ),
                                    if (tag.isNotEmpty) ...[
                                      const SizedBox(width: 6),
                                      Container(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 5,
                                          vertical: 1,
                                        ),
                                        decoration: BoxDecoration(
                                          color: Colors.white.withValues(
                                            alpha: highDeleteTint ? 0.16 : 0.08,
                                          ),
                                          borderRadius: BorderRadius.circular(
                                            5,
                                          ),
                                        ),
                                        child: Text(
                                          tag,
                                          style: TextStyle(
                                            fontSize: 9.5,
                                            fontWeight: FontWeight.w600,
                                            color: highDeleteTint
                                                ? Colors.white.withValues(
                                                    alpha: 0.92,
                                                  )
                                                : const Color(0xFFB4B4BC),
                                          ),
                                        ),
                                      ),
                                    ],
                                    if (item.durationMs.toInt() > 0) ...[
                                      const SizedBox(width: 6),
                                      Text(
                                        durStr,
                                        style: TextStyle(
                                          fontSize: 11,
                                          color: highDeleteTint
                                              ? Colors.white.withValues(
                                                  alpha: 0.84,
                                                )
                                              : AgileUiColors.textSub,
                                          fontFeatures: const [
                                            FontFeature.tabularFigures(),
                                          ],
                                        ),
                                      ),
                                    ],
                                  ],
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(width: 4),
                          // Fluid-style right vertical 2-dot (`:`) dual-axis handle:
                          // drag up/down -> reorder; drag left -> animated opening-lid trash delete!
                          AgileSpringDragHandle(
                            itemKey: itemKey,
                            index: index,
                            child: SizedBox(
                              width: 48,
                              height: 62,
                              child: Center(
                                key: ValueKey<String>('agile_q_handle_$index'),
                                child: WindChimeIcon(
                                  WindChimeIconData.dragHandle,
                                  size: 20,
                                  color: highDeleteTint
                                      ? Colors.white
                                      : (isDragging
                                            ? accent
                                            : AgileUiColors.textSub),
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                    );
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
