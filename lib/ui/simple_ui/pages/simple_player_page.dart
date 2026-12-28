import 'dart:async';
import 'dart:math' as math;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:windchime/core/l10n/windchime_l10n.dart';
import 'package:windchime/core/platform/platform_bridge.dart';
import 'package:windchime/core/platform/windchime_haptics.dart';
import 'package:windchime/core/state/navigation_state.dart';
import 'package:windchime/core/state/windchime_state.dart';
import 'package:windchime/src/rust/api/commands/playback.dart' as rust_pb;
import 'package:windchime/src/rust/api/dto.dart';
import 'package:windchime/ui/fluid_ui/theme/windchime_motion.dart';
import 'package:windchime/ui/simple_ui/simple_ui_theme.dart';

/// Tab 1 (`播放页` / Player) for `simple_ui` (简约):
///
/// - Pure `#000000` black canvas, zero blur, zero spinning vinyl ticker.
/// - Clean top utility row (audio format pill -> pipeline sheet, lyrics toggle, sleep timer).
/// - Simple 200ms fade/slide `AnimatedSwitcher` between static rounded album art and
///   lightweight synced lyrics list.
/// - Isolated 5Hz native Material 3 `Slider` progress bar + 5-key transport + volume sheet.
class SimplePlayerPage extends ConsumerStatefulWidget {
  const SimplePlayerPage({super.key});

  @override
  ConsumerState<SimplePlayerPage> createState() => _SimplePlayerPageState();
}

class _SimplePlayerPageState extends ConsumerState<SimplePlayerPage>
    with AutomaticKeepAliveClientMixin {
  @override
  bool get wantKeepAlive => true;

  Future<void> _cyclePlayMode(PlayModeDto current, WindChimeL10n l10n) async {
    WindChimeHaptics.tap();
    final next = switch (current) {
      PlayModeDto.listLoop => PlayModeDto.singleLoop,
      PlayModeDto.singleLoop => PlayModeDto.shuffle,
      PlayModeDto.shuffle => PlayModeDto.sequential,
      PlayModeDto.sequential => PlayModeDto.listLoop,
    };
    await rust_pb.setPlayMode(mode: next);
    ref.read(toastProvider.notifier).show(l10n.playModeLabel(next));
  }

  IconData _playModeIcon(PlayModeDto mode) {
    return switch (mode) {
      PlayModeDto.singleLoop => Icons.repeat_one_rounded,
      PlayModeDto.listLoop => Icons.repeat_rounded,
      PlayModeDto.shuffle => Icons.shuffle_rounded,
      PlayModeDto.sequential => Icons.playlist_play_rounded,
    };
  }

  void _showAudioPipelineSheet(BuildContext context) {
    WindChimeHaptics.tap();
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (_) => const _SimpleAudioPipelineSheet(),
    );
  }

  void _showSleepTimerSheet(BuildContext context) {
    WindChimeHaptics.tap();
    showModalBottomSheet<void>(
      context: context,
      builder: (_) => const _SimpleSleepTimerSheet(),
    );
  }

  void _showVolumeSheet(BuildContext context) {
    WindChimeHaptics.tap();
    showModalBottomSheet<void>(
      context: context,
      builder: (_) => const _SimpleVolumeSheet(),
    );
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final track = ref.watch(playbackProvider.select((s) => s.track));
    final isPlaying = ref.watch(playbackProvider.select((s) => s.isPlaying));
    final playMode = ref.watch(playbackProvider.select((s) => s.playMode));
    final isFavorite = ref.watch(playbackProvider.select((s) => s.isFavorite));
    final coverPath = ref.watch(
      playbackProvider.select((s) => s.activeMediumCoverPath),
    );
    final showLyrics = ref.watch(
      shellNavigationProvider.select((s) => s.playerLyricsVisible),
    );
    final sleepState = ref.watch(sleepTimerProvider);
    final l10n = ref.watch(windChimeL10nProvider);
    final accent = Theme.of(context).colorScheme.primary;
    final onAccent = Theme.of(context).colorScheme.onPrimary;

    final hasTrack = track != null;
    final title = track?.title ?? l10n.unknownTrack;
    final artist = hasTrack
        ? l10n.localizeArtist(track.artistDisplay)
        : l10n.unknownArtist;
    final formatTag = track != null
        ? formatSimpleAudioTag(
            sampleRateHz: track.sampleRateHz,
            bitDepth: track.bitDepth,
            formatName: track.codec.isNotEmpty
                ? track.codec
                : track.format.name,
          )
        : '';

    return SafeArea(
      bottom: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 8, 20, 12),
        child: Column(
          children: [
            // 1. Compact top bar: audio quality badge | lyrics toggle | sleep timer
            SizedBox(
              height: 44,
              child: Row(
                children: [
                  if (formatTag.isNotEmpty)
                    InkWell(
                      borderRadius: BorderRadius.circular(14),
                      onTap: () => _showAudioPipelineSheet(context),
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 5,
                        ),
                        decoration: BoxDecoration(
                          color: SimpleUiColors.surfaceElevated,
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(
                            color: SimpleUiColors.divider,
                            width: 0.8,
                          ),
                        ),
                        child: Text(
                          formatTag,
                          style: const TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w600,
                            color: SimpleUiColors.textSecondary,
                            fontFeatures: [FontFeature.tabularFigures()],
                          ),
                        ),
                      ),
                    )
                  else
                    Text(
                      l10n.appName,
                      style: const TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w700,
                        color: SimpleUiColors.textPrimary,
                      ),
                    ),
                  const Spacer(),
                  IconButton(
                    tooltip: l10n.isEn ? 'Lyrics' : '歌词',
                    onPressed: () {
                      WindChimeHaptics.tap();
                      ref
                          .read(shellNavigationProvider.notifier)
                          .setPlayerLyricsVisible(!showLyrics);
                    },
                    icon: Icon(
                      Icons.lyrics_outlined,
                      size: 22,
                      color: showLyrics
                          ? accent
                          : SimpleUiColors.textSecondary,
                    ),
                  ),
                  IconButton(
                    tooltip: l10n.sleepTimer,
                    onPressed: () => _showSleepTimerSheet(context),
                    icon: Icon(
                      sleepState.active
                          ? Icons.timer_rounded
                          : Icons.timer_outlined,
                      size: 22,
                      color: sleepState.active
                          ? accent
                          : SimpleUiColors.textSecondary,
                    ),
                  ),
                  IconButton(
                    tooltip: l10n.isEn ? 'Volume' : '音量',
                    onPressed: () => _showVolumeSheet(context),
                    icon: const Icon(
                      Icons.volume_up_rounded,
                      size: 22,
                      color: SimpleUiColors.textSecondary,
                    ),
                  ),
                ],
              ),
            ),

            // 2. Center Cover <-> Synced Lyrics stage (simple fade transition)
            Expanded(
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final artSize = math
                      .min(constraints.maxWidth, constraints.maxHeight - 16)
                      .clamp(160.0, 340.0);
                  return AnimatedSwitcher(
                    duration: const Duration(milliseconds: 200),
                    switchInCurve: Curves.easeOut,
                    switchOutCurve: Curves.easeIn,
                    child: showLyrics
                        ? const _SimpleLyricsPane(
                            key: ValueKey<String>('simple_lyrics_pane'),
                          )
                        : Center(
                            key: const ValueKey<String>('simple_cover_pane'),
                            child: GestureDetector(
                              onTap: () {
                                WindChimeHaptics.tap();
                                ref
                                    .read(shellNavigationProvider.notifier)
                                    .setPlayerLyricsVisible(true);
                              },
                              child: SimpleCoverArt(
                                coverPath: coverPath,
                                size: artSize,
                                borderRadius: 16,
                                cacheWidth: 720,
                              ),
                            ),
                          ),
                  );
                },
              ),
            ),

            const SizedBox(height: 12),

            // 3. Title / Artist + Favorite Heart
            Row(
              children: [
                Expanded(
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: () {
                      WindChimeHaptics.tap();
                      ref
                          .read(shellNavigationProvider.notifier)
                          .jumpToQueueCentered();
                    },
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 20,
                            fontWeight: FontWeight.w700,
                            color: SimpleUiColors.textPrimary,
                          ),
                        ),
                        const SizedBox(height: 3),
                        Text(
                          artist,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 13.5,
                            color: SimpleUiColors.textSecondary,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                IconButton(
                  tooltip: isFavorite ? l10n.unlike : l10n.like,
                  onPressed: !hasTrack
                      ? null
                      : () {
                          WindChimeHaptics.tap();
                          unawaited(
                            ref
                                .read(engineControllerProvider)
                                .toggleCurrentFavorite(),
                          );
                        },
                  icon: Icon(
                    isFavorite
                        ? Icons.favorite_rounded
                        : Icons.favorite_border_rounded,
                    size: 26,
                    color: isFavorite ? accent : SimpleUiColors.textSecondary,
                  ),
                ),
              ],
            ),

            const SizedBox(height: 8),

            // 4. Isolated 5Hz native Material 3 Slider progress bar
            _SimpleProgressSection(
              onTapAudioBrief: () => _showAudioPipelineSheet(context),
            ),

            const SizedBox(height: 8),

            // 5. Transport controls (Mode | Prev | Play/Pause | Next | Queue)
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                IconButton(
                  tooltip: l10n.playModeLabel(playMode),
                  onPressed: () => unawaited(_cyclePlayMode(playMode, l10n)),
                  icon: Icon(
                    _playModeIcon(playMode),
                    size: 24,
                    color: SimpleUiColors.textSecondary,
                  ),
                ),
                IconButton(
                  tooltip: l10n.prevTrack,
                  onPressed: !hasTrack
                      ? null
                      : () {
                          WindChimeHaptics.impact();
                          ref
                              .read(playbackProvider.notifier)
                              .hintTrackSwitchDirection(-1);
                          unawaited(rust_pb.prevTrack());
                        },
                  icon: const Icon(
                    Icons.skip_previous_rounded,
                    size: 34,
                    color: SimpleUiColors.textPrimary,
                  ),
                ),
                SizedBox(
                  width: 64,
                  height: 64,
                  child: FilledButton(
                    style: FilledButton.styleFrom(
                      backgroundColor: accent,
                      foregroundColor: onAccent,
                      shape: const CircleBorder(),
                      padding: EdgeInsets.zero,
                    ),
                    onPressed: !hasTrack
                        ? null
                        : () {
                            WindChimeHaptics.impact();
                            unawaited(rust_pb.togglePlayPause());
                          },
                    child: Icon(
                      isPlaying
                          ? Icons.pause_rounded
                          : Icons.play_arrow_rounded,
                      size: 36,
                    ),
                  ),
                ),
                IconButton(
                  tooltip: l10n.nextTrack,
                  onPressed: !hasTrack
                      ? null
                      : () {
                          WindChimeHaptics.impact();
                          ref
                              .read(playbackProvider.notifier)
                              .hintTrackSwitchDirection(1);
                          unawaited(rust_pb.nextTrack());
                        },
                  icon: const Icon(
                    Icons.skip_next_rounded,
                    size: 34,
                    color: SimpleUiColors.textPrimary,
                  ),
                ),
                IconButton(
                  tooltip: l10n.playlistHeaderTitle,
                  onPressed: () {
                    WindChimeHaptics.tap();
                    ref
                        .read(shellNavigationProvider.notifier)
                        .jumpToQueueCentered();
                  },
                  icon: const Icon(
                    Icons.queue_music_rounded,
                    size: 24,
                    color: SimpleUiColors.textSecondary,
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// Isolated 5Hz progress consumer so 200ms position ticks NEVER rebuild the cover or buttons!
class _SimpleProgressSection extends ConsumerStatefulWidget {
  const _SimpleProgressSection({required this.onTapAudioBrief});

  final VoidCallback onTapAudioBrief;

  @override
  ConsumerState<_SimpleProgressSection> createState() =>
      _SimpleProgressSectionState();
}

class _SimpleProgressSectionState
    extends ConsumerState<_SimpleProgressSection> {
  double? _dragMs;

  @override
  Widget build(BuildContext context) {
    final pos = ref.watch(playbackPositionProvider);
    final fallbackDur = ref.watch(playbackProvider.select((s) => s.durationMs));
    final showAudioInfo = ref.watch(
      uiPrefsProvider.select((s) => s.progressShowAudioInfo),
    );
    final route = ref.watch(audioOutputRouteProvider);
    final diag = ref.watch(
      engineBootstrapProvider.select((s) => s.diagnostics),
    );
    final l10n = ref.watch(windChimeL10nProvider);

    final dur = pos.durationMs > 0 ? pos.durationMs : fallbackDur;
    final maxMs = dur > 0 ? dur.toDouble() : 1.0;
    final valueMs = (_dragMs ?? pos.positionMs.toDouble()).clamp(0.0, maxMs);

    final outSrHz = diag?.actualOutputSampleRateHz ?? 0;
    final srLabel = outSrHz > 0
        ? '${(outSrHz / 1000.0).toStringAsFixed(outSrHz % 1000 == 0 ? 0 : 1)}kHz'
        : '';
    final brief = showAudioInfo
        ? [
            if (srLabel.isNotEmpty) srLabel,
            route.deviceName.isNotEmpty ? route.deviceName : l10n.routeSpeaker,
          ].join(' · ')
        : '';

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        SliderTheme(
          data: SliderTheme.of(context).copyWith(
            trackHeight: 3.5,
          ),
          child: Slider(
            value: valueMs,
            min: 0.0,
            max: maxMs,
            onChangeStart: dur <= 0
                ? null
                : (v) {
                    setState(() => _dragMs = v);
                    ref
                        .read(playbackPositionProvider.notifier)
                        .setScrubbing(true, previewPositionMs: v.round());
                  },
            onChanged: dur <= 0
                ? null
                : (v) {
                    setState(() => _dragMs = v);
                    ref
                        .read(playbackPositionProvider.notifier)
                        .setScrubbing(true, previewPositionMs: v.round());
                  },
            onChangeEnd: dur <= 0
                ? null
                : (v) {
                    final target = v.round();
                    setState(() => _dragMs = null);
                    ref
                        .read(playbackPositionProvider.notifier)
                        .setScrubbing(false);
                    unawaited(
                      ref.read(engineControllerProvider).seekAndSync(target),
                    );
                  },
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 6),
          child: Row(
            children: [
              Text(
                formatDurationMs(valueMs.round()),
                style: const TextStyle(
                  fontSize: 11.5,
                  color: SimpleUiColors.textSecondary,
                  fontFeatures: [FontFeature.tabularFigures()],
                ),
              ),
              if (brief.isNotEmpty)
                Expanded(
                  child: GestureDetector(
                    onTap: widget.onTapAudioBrief,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                      child: Text(
                        brief,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        textAlign: TextAlign.center,
                        style: const TextStyle(
                          fontSize: 11,
                          color: SimpleUiColors.textMuted,
                        ),
                      ),
                    ),
                  ),
                )
              else
                const Spacer(),
              Text(
                formatDurationMs(dur),
                style: const TextStyle(
                  fontSize: 11.5,
                  color: SimpleUiColors.textSecondary,
                  fontFeatures: [FontFeature.tabularFigures()],
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

/// Lightweight zero-blur synced lyrics pane for `simple_ui`.
class _SimpleLyricsPane extends ConsumerStatefulWidget {
  const _SimpleLyricsPane({super.key});

  @override
  ConsumerState<_SimpleLyricsPane> createState() => _SimpleLyricsPaneState();
}

class _SimpleLyricsPaneState extends ConsumerState<_SimpleLyricsPane> {
  final ScrollController _scrollController = ScrollController();
  int _lastActiveIdx = -1;

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  int _findActiveIndex(List<LyricLineDto> lines, int posMs, bool isSynced) {
    if (!isSynced || lines.isEmpty) return -1;
    int active = -1;
    for (int i = 0; i < lines.length; i++) {
      final t = lines[i].timeMs?.toInt();
      if (t != null && t <= posMs + 150) {
        active = i;
      } else if (t != null && t > posMs + 150) {
        break;
      }
    }
    return active;
  }

  @override
  Widget build(BuildContext context) {
    final lyricsState = ref.watch(trackLyricsProvider);
    final posMs = ref.watch(playbackPositionProvider.select((s) => s.positionMs));
    final fontSize = ref.watch(uiPrefsProvider.select((s) => s.lyricsFontSize));
    final priority = ref.watch(uiPrefsProvider.select((s) => s.lyricsPriority));
    final l10n = ref.watch(windChimeL10nProvider);
    final accent = Theme.of(context).colorScheme.primary;

    final data = lyricsState.data;
    final lines = data?.lines ?? const <LyricLineDto>[];
    final isSynced = data?.isSynced ?? false;
    final activeIdx = _findActiveIndex(lines, posMs, isSynced);

    if (activeIdx >= 0 &&
        activeIdx != _lastActiveIdx &&
        _scrollController.hasClients) {
      _lastActiveIdx = activeIdx;
      final approxExtent = fontSize * 2.2 + 16;
      final viewport = _scrollController.position.viewportDimension;
      final maxScroll = _scrollController.position.maxScrollExtent;
      final target = (activeIdx * approxExtent - viewport * 0.35).clamp(
        0.0,
        maxScroll,
      );
      unawaited(
        _scrollController.animateTo(
          target,
          duration: const Duration(milliseconds: 220),
          curve: Curves.easeOutCubic,
        ),
      );
    }

    return Column(
      children: [
        // Compact inline lyrics controls: Embedded/LRC toggle | A- / size / A+
        Row(
          children: [
            ChoiceChip(
              label: Text(
                priority == LyricsSourcePriorityDto.embeddedFirst
                    ? l10n.lyricsEmbeddedFirst
                    : l10n.lyricsLrcFirst,
                style: const TextStyle(fontSize: 12),
              ),
              selected: true,
              onSelected: (_) {
                WindChimeHaptics.tap();
                final next = priority == LyricsSourcePriorityDto.embeddedFirst
                    ? LyricsSourcePriorityDto.lrcFirst
                    : LyricsSourcePriorityDto.embeddedFirst;
                unawaited(
                  ref.read(uiPrefsProvider.notifier).setLyricsPriority(next),
                );
              },
            ),
            const Spacer(),
            IconButton(
              visualDensity: VisualDensity.compact,
              tooltip: l10n.lyricsFontSmaller,
              onPressed: () {
                WindChimeHaptics.tap();
                unawaited(
                  ref
                      .read(uiPrefsProvider.notifier)
                      .setLyricsFontSize(fontSize - 2),
                );
              },
              icon: const Icon(Icons.text_decrease_rounded, size: 18),
            ),
            Text(
              '${fontSize.round()}',
              style: const TextStyle(
                fontSize: 12,
                color: SimpleUiColors.textSecondary,
                fontFeatures: [FontFeature.tabularFigures()],
              ),
            ),
            IconButton(
              visualDensity: VisualDensity.compact,
              tooltip: l10n.lyricsFontLarger,
              onPressed: () {
                WindChimeHaptics.tap();
                unawaited(
                  ref
                      .read(uiPrefsProvider.notifier)
                      .setLyricsFontSize(fontSize + 2),
                );
              },
              icon: const Icon(Icons.text_increase_rounded, size: 18),
            ),
          ],
        ),
        const SizedBox(height: 6),
        Expanded(
          child: !lyricsState.hasLyrics
              ? GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () => ref
                      .read(shellNavigationProvider.notifier)
                      .setPlayerLyricsVisible(false),
                  child: Center(
                    child: Text(
                      l10n.lyricsEmptyPlaceholder,
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: fontSize.clamp(14.0, 22.0),
                        color: SimpleUiColors.textSecondary,
                      ),
                    ),
                  ),
                )
              : ListView.builder(
                  controller: _scrollController,
                  padding: const EdgeInsets.symmetric(vertical: 40),
                  itemCount: lines.length,
                  itemBuilder: (context, index) {
                    final line = lines[index];
                    final isActive = index == activeIdx;
                    final lineMs = line.timeMs?.toInt();
                    return InkWell(
                      onTap: lineMs == null
                          ? null
                          : () {
                              WindChimeHaptics.tap();
                              unawaited(
                                ref
                                    .read(engineControllerProvider)
                                    .seekAndSync(lineMs),
                              );
                            },
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          vertical: 8,
                          horizontal: 8,
                        ),
                        child: Column(
                          children: [
                            Text(
                              line.text,
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                fontSize: isActive ? fontSize + 1.5 : fontSize,
                                fontWeight: isActive
                                    ? FontWeight.w700
                                    : FontWeight.w400,
                                color: isActive
                                    ? accent
                                    : SimpleUiColors.textSecondary,
                              ),
                            ),
                            if (line.translation != null &&
                                line.translation!.trim().isNotEmpty) ...[
                              const SizedBox(height: 2),
                              Text(
                                line.translation!,
                                textAlign: TextAlign.center,
                                style: TextStyle(
                                  fontSize: math.max(11.0, fontSize - 2.5),
                                  color: isActive
                                      ? SimpleUiColors.textPrimary
                                      : SimpleUiColors.textMuted,
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                    );
                  },
                ),
        ),
      ],
    );
  }
}

class _SimpleSleepTimerSheet extends ConsumerStatefulWidget {
  const _SimpleSleepTimerSheet();

  @override
  ConsumerState<_SimpleSleepTimerSheet> createState() =>
      _SimpleSleepTimerSheetState();
}

class _SimpleSleepTimerSheetState
    extends ConsumerState<_SimpleSleepTimerSheet> {
  static const List<int> _presets = [10, 15, 30, 45, 60, 90];
  int _selectedMinutes = 30;

  @override
  Widget build(BuildContext context) {
    final timerState = ref.watch(sleepTimerProvider);
    final stopAfterCurrent = ref.watch(
      uiPrefsProvider.select((s) => s.sleepStopAfterCurrent),
    );
    final l10n = ref.watch(windChimeL10nProvider);
    final accent = Theme.of(context).colorScheme.primary;

    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 16, 20, 20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              l10n.sleepTimer,
              style: const TextStyle(
                fontSize: 17,
                fontWeight: FontWeight.w700,
                color: SimpleUiColors.textPrimary,
              ),
            ),
            if (timerState.active) ...[
              const SizedBox(height: 6),
              Text(
                (timerState.stopAfterCurrent && timerState.remainingSec == 0)
                    ? l10n.sleepWaitingTrackEnd
                    : l10n.remainingTime(
                        formatDurationMs(timerState.remainingSec * 1000),
                      ),
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: accent,
                ),
              ),
            ],
            const SizedBox(height: 14),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final m in _presets)
                  ChoiceChip(
                    label: Text('${m}min'),
                    selected: _selectedMinutes == m,
                    onSelected: (_) {
                      WindChimeHaptics.tap();
                      setState(() => _selectedMinutes = m);
                    },
                  ),
              ],
            ),
            const SizedBox(height: 10),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(
                l10n.stopAfterCurrentTrack,
                style: const TextStyle(fontSize: 13.5),
              ),
              value: stopAfterCurrent,
              onChanged: (v) {
                WindChimeHaptics.tap();
                unawaited(
                  ref
                      .read(uiPrefsProvider.notifier)
                      .setSleepStopAfterCurrent(v),
                );
              },
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton(
                    onPressed: () {
                      WindChimeHaptics.tap();
                      if (timerState.active) {
                        unawaited(rust_pb.cancelSleepTimer());
                      }
                      Navigator.of(context).pop();
                    },
                    child: Text(
                      timerState.active ? l10n.cancelTimer : l10n.cancel,
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: FilledButton(
                    onPressed: () {
                      WindChimeHaptics.tap();
                      unawaited(
                        rust_pb.setSleepTimer(
                          durationSec: _selectedMinutes * 60,
                          stopAfterCurrent: stopAfterCurrent,
                        ),
                      );
                      Navigator.of(context).pop();
                    },
                    child: Text(l10n.startTimer),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _SimpleAudioPipelineSheet extends ConsumerWidget {
  const _SimpleAudioPipelineSheet();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final track = ref.watch(playbackProvider.select((s) => s.track));
    final diag = ref.watch(
      engineBootstrapProvider.select((s) => s.diagnostics),
    );
    final route = ref.watch(audioOutputRouteProvider);
    final l10n = ref.watch(windChimeL10nProvider);

    final audioInfo = track != null
        ? '${track.codec.isNotEmpty ? track.codec.toUpperCase() : track.format.name.toUpperCase()} · '
              '${formatSimpleAudioTag(sampleRateHz: track.sampleRateHz, bitDepth: track.bitDepth, formatName: '')} · '
              '${track.channels}ch'
        : l10n.unknownTrack;

    final resampling = diag?.resamplingActive ?? false;
    final trackInfo =
        '32bit DSP · ${resampling ? l10n.pipelineResampleActive : l10n.pipelineResampleBypass}';

    final backendLabel = switch (diag?.activeBackend) {
      AudioBackendKindDto.openSlEs => 'OpenSL ES',
      AudioBackendKindDto.audioTrack => 'AudioTrack',
      AudioBackendKindDto.cpalDesktop => 'Desktop',
      AudioBackendKindDto.null_ => 'Null',
      _ => 'AAudio',
    };
    final outSr = diag?.actualOutputSampleRateHz ?? 0;
    final srText = outSr > 0
        ? '${(outSr / 1000.0).toStringAsFixed(outSr % 1000 == 0 ? 0 : 1)} kHz'
        : '--';
    final outputInfo = '$backendLabel · $srText · XRuns: ${diag?.xrunCount ?? BigInt.zero}';

    final hwKind = switch (route.kind) {
      AudioOutputRouteKind.wired => l10n.routeWired,
      AudioOutputRouteKind.bluetooth =>
        route.bluetoothCodec.isNotEmpty
            ? '${l10n.routeBluetooth} (${route.bluetoothCodec})'
            : l10n.routeBluetooth,
      AudioOutputRouteKind.usbSystem => l10n.routeUsbSystem,
      AudioOutputRouteKind.usbExclusiveReserved => l10n.routeUsbSystem,
      AudioOutputRouteKind.speaker => l10n.routeSpeaker,
    };
    final hwInfo = '$hwKind · ${route.deviceName}';

    Widget stage(String idx, String title, String detail) {
      return Container(
        margin: const EdgeInsets.only(bottom: 8),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        decoration: BoxDecoration(
          color: SimpleUiColors.surface,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: SimpleUiColors.divider, width: 0.8),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '$idx.',
              style: const TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w700,
                color: SimpleUiColors.textSecondary,
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: const TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w700,
                      color: SimpleUiColors.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    detail,
                    style: const TextStyle(
                      fontSize: 12,
                      color: SimpleUiColors.textSecondary,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      );
    }

    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 16, 20, 20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              l10n.pipelineTitle,
              style: const TextStyle(
                fontSize: 17,
                fontWeight: FontWeight.w700,
                color: SimpleUiColors.textPrimary,
              ),
            ),
            const SizedBox(height: 14),
            stage('1', l10n.pipelineStageAudio, audioInfo),
            stage('2', l10n.pipelineStageTrack, trackInfo),
            stage('3', l10n.pipelineStageOutput, outputInfo),
            stage('4', l10n.pipelineStageHardware, hwInfo),
          ],
        ),
      ),
    );
  }
}

class _SimpleVolumeSheet extends ConsumerStatefulWidget {
  const _SimpleVolumeSheet();

  @override
  ConsumerState<_SimpleVolumeSheet> createState() => _SimpleVolumeSheetState();
}

class _SimpleVolumeSheetState extends ConsumerState<_SimpleVolumeSheet> {
  HardwareVolumeSnapshot _vol = const HardwareVolumeSnapshot(
    min: 0,
    current: 8,
    max: 15,
  );

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    final snap = await WindChimePlatformBridge.instance.getSystemVolume();
    if (mounted) setState(() => _vol = snap);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = ref.watch(windChimeL10nProvider);
    final minV = _vol.min.toDouble();
    final maxV = math.max(_vol.max, _vol.min + 1).toDouble();
    final curV = _vol.current.toDouble().clamp(minV, maxV);

    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 16, 20, 24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Text(
                  l10n.isEn ? 'Media Volume' : '媒体音量',
                  style: const TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                    color: SimpleUiColors.textPrimary,
                  ),
                ),
                const Spacer(),
                Text(
                  '${_vol.current} / ${_vol.max}',
                  style: const TextStyle(
                    fontSize: 13,
                    color: SimpleUiColors.textSecondary,
                    fontFeatures: [FontFeature.tabularFigures()],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            Slider(
              value: curV,
              min: minV,
              max: maxV,
              onChanged: (v) {
                final next = v.round();
                if (next == _vol.current) return;
                setState(
                  () => _vol = HardwareVolumeSnapshot(
                    min: _vol.min,
                    current: next,
                    max: _vol.max,
                    stepUnit: _vol.stepUnit,
                  ),
                );
                unawaited(
                  WindChimePlatformBridge.instance.setSystemVolume(next),
                );
              },
            ),
          ],
        ),
      ),
    );
  }
}
