import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:windchime/core/l10n/windchime_l10n.dart';
import 'package:windchime/core/platform/windchime_haptics.dart';
import 'package:windchime/core/state/navigation_state.dart';
import 'package:windchime/core/state/windchime_state.dart';
import 'package:windchime/src/rust/api/commands/playback.dart' as rust_pb;
import 'package:windchime/src/rust/api/dto.dart';
import 'package:windchime/ui/simple_ui/simple_ui_theme.dart';

/// Tab 0 (`列表` / Playback Queue) for `simple_ui` (简约):
///
/// - Pure-black native Material 3 `AppBar` with track counter, locate-current button,
///   and one-tap shuffle / long-press auto-shuffle lock button.
/// - True virtualized `ListView.builder` (`itemExtent: 64`) supporting arbitrary queue sizes
///   with zero blur overhead, tap-to-play, and lightweight remove action.
class SimpleQueuePage extends ConsumerStatefulWidget {
  const SimpleQueuePage({super.key});

  @override
  ConsumerState<SimpleQueuePage> createState() => _SimpleQueuePageState();
}

class _SimpleQueuePageState extends ConsumerState<SimpleQueuePage>
    with AutomaticKeepAliveClientMixin {
  static const double _itemExtent = 64.0;
  final ScrollController _scrollController = ScrollController();

  @override
  bool get wantKeepAlive => true;

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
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

    return Scaffold(
      backgroundColor: SimpleUiColors.background,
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
                  color: SimpleUiColors.textSecondary,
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
          GestureDetector(
            onLongPress: () => unawaited(_handleShuffleLongPress(l10n)),
            child: IconButton(
              tooltip: shuffleLocked
                  ? l10n.shuffleLockedSemantic
                  : l10n.shuffleQueueSemantic,
              onPressed: () => unawaited(_handleShuffleTap(l10n)),
              icon: Icon(
                shuffleLocked
                    ? Icons.shuffle_on_rounded
                    : Icons.shuffle_rounded,
                size: 22,
                color: shuffleLocked ? accent : SimpleUiColors.textPrimary,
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
            color: SimpleUiColors.divider,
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
                      color: SimpleUiColors.textMuted,
                    ),
                    const SizedBox(height: 12),
                    Text(
                      l10n.emptyQueuePrompt,
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                        fontSize: 14,
                        color: SimpleUiColors.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
            )
          : Scrollbar(
              controller: _scrollController,
              child: ListView.builder(
                controller: _scrollController,
                itemExtent: _itemExtent,
                itemCount: queue.totalCount,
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
                    return ListTile(
                      dense: true,
                      title: Text(
                        l10n.loadingQueueItem,
                        style: const TextStyle(
                          fontSize: 13,
                          color: SimpleUiColors.textMuted,
                        ),
                      ),
                    );
                  }
                  final isCurrent = queue.currentIndex == index;
                  return _SimpleQueueRow(
                    index: index,
                    item: item,
                    isCurrent: isCurrent,
                    accent: accent,
                    l10n: l10n,
                    onTap: () {
                      WindChimeHaptics.tap();
                      unawaited(rust_pb.playQueueIndex(index: index));
                    },
                    onRemove: () {
                      WindChimeHaptics.tap();
                      unawaited(rust_pb.removeQueueItem(index: index));
                    },
                  );
                },
              ),
            ),
    );
  }
}

class _SimpleQueueRow extends StatelessWidget {
  const _SimpleQueueRow({
    required this.index,
    required this.item,
    required this.isCurrent,
    required this.accent,
    required this.l10n,
    required this.onTap,
    required this.onRemove,
  });

  final int index;
  final QueueItemDto item;
  final bool isCurrent;
  final Color accent;
  final WindChimeL10n l10n;
  final VoidCallback onTap;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) {
    final artist = l10n.localizeArtist(item.artistDisplay);
    final spec = formatSimpleAudioTag(
      sampleRateHz: item.sampleRateHz,
      bitDepth: item.bitDepth,
      formatName: '',
    );
    final subtitle = spec.isNotEmpty ? '$artist · $spec' : artist;

    return InkWell(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.fromLTRB(14, 0, 6, 0),
        color: isCurrent
            ? accent.withValues(alpha: 0.08)
            : Colors.transparent,
        child: Row(
          children: [
            SimpleCoverArt(
              coverPath: item.thumbCoverPath,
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
                    item.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 14.5,
                      fontWeight: isCurrent ? FontWeight.w700 : FontWeight.w500,
                      color: isCurrent ? accent : SimpleUiColors.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    subtitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 12,
                      color: SimpleUiColors.textSecondary,
                      fontFeatures: [FontFeature.tabularFigures()],
                    ),
                  ),
                ],
              ),
            ),
            IconButton(
              visualDensity: VisualDensity.compact,
              onPressed: onRemove,
              icon: const Icon(
                Icons.close_rounded,
                size: 18,
                color: SimpleUiColors.textMuted,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
