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
import 'package:windchime/ui/native_ui/native_ui_theme.dart';

/// Tab 1 (`播放页` / Player) for `native_ui` (简约):
///
/// - Pure `#000000` black canvas, zero blur, zero spinning vinyl ticker.
/// - Clean top utility row (audio format pill -> pipeline sheet, lyrics toggle, sleep timer).
/// - Simple 200ms fade/slide `AnimatedSwitcher` between static rounded album art and
///   lightweight synced lyrics list.
/// - Isolated 5Hz native Material 3 `Slider` progress bar + 5-key transport + volume sheet.
class NativePlayerPage extends ConsumerStatefulWidget {
  const NativePlayerPage({super.key});

  @override
  ConsumerState<NativePlayerPage> createState() => _NativePlayerPageState();
}

class _NativePlayerPageState extends ConsumerState<NativePlayerPage>
    with AutomaticKeepAliveClientMixin, SingleTickerProviderStateMixin {
  final GlobalKey _transportRowKey = GlobalKey();
  late final AnimationController _volCtrl;
  StreamSubscription<HardwareVolumeSnapshot>? _volSub;
  HardwareVolumeSnapshot _vol = const HardwareVolumeSnapshot(
    min: 0,
    current: 8,
    max: 15,
  );
  bool _volumeExpanded = false;
  bool _draggingVolume = false;

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    _volCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 280),
      value: 0.0,
    );
    unawaited(_refreshVolume());
    _volSub = WindChimePlatformBridge.instance.hardwareVolumeChanges.listen((
      snap,
    ) {
      if (mounted) setState(() => _vol = snap);
    });
  }

  @override
  void dispose() {
    _volSub?.cancel();
    _volCtrl.dispose();
    super.dispose();
  }

  Future<void> _refreshVolume() async {
    try {
      final snap = await WindChimePlatformBridge.instance.getSystemVolume();
      if (mounted) setState(() => _vol = snap);
    } catch (_) {
      // Safe fallback in headless tests
    }
  }

  void _setVolumeExpanded(bool expanded) {
    if (_volumeExpanded == expanded) return;
    setState(() {
      _volumeExpanded = expanded;
      if (!expanded) _draggingVolume = false;
    });
    if (expanded) {
      unawaited(_refreshVolume());
      unawaited(
        _volCtrl.animateTo(
          1.0,
          duration: const Duration(milliseconds: 280),
          curve: Curves.easeOutCubic,
        ),
      );
    } else {
      unawaited(
        _volCtrl.animateTo(
          0.0,
          duration: const Duration(milliseconds: 240),
          curve: Curves.easeOutCubic,
        ),
      );
    }
  }

  bool _hitInsideTransportRow(Offset globalPos) {
    final box =
        _transportRowKey.currentContext?.findRenderObject() as RenderBox?;
    if (box == null || !box.hasSize) return false;
    final topLeft = box.localToGlobal(Offset.zero);
    final rect = topLeft & box.size;
    // Allow generous vertical slack for the floating volume number bubble above the slider
    return rect.inflate(16).contains(globalPos);
  }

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
      PlayModeDto.sequential => Icons.last_page_rounded,
    };
  }

  void _showAudioPipelineSheet(BuildContext context) {
    WindChimeHaptics.tap();
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (_) => const _NativeAudioPipelineSheet(),
    );
  }

  void _showSleepTimerSheet(BuildContext context) {
    WindChimeHaptics.tap();
    showModalBottomSheet<void>(
      context: context,
      builder: (_) => const _NativeSleepTimerSheet(),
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
        ? formatNativeAudioTag(
            sampleRateHz: track.sampleRateHz,
            bitDepth: track.bitDepth,
            formatName: track.codec.isNotEmpty
                ? track.codec
                : track.format.name,
          )
        : '';

    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: (e) {
        if (_volumeExpanded && !_hitInsideTransportRow(e.position)) {
          _setVolumeExpanded(false);
        }
      },
      child: SafeArea(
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
                    ActionChip(
                      visualDensity: VisualDensity.compact,
                      avatar: const Icon(Icons.graphic_eq_rounded, size: 15),
                      label: Text(
                        formatTag,
                        style: const TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w600,
                          fontFeatures: [FontFeature.tabularFigures()],
                        ),
                      ),
                      onPressed: () => _showAudioPipelineSheet(context),
                    )
                  else
                    Text(
                      l10n.appName,
                      style: const TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w700,
                        color: NativeUiColors.textPrimary,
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
                          : NativeUiColors.textSecondary,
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
                          : NativeUiColors.textSecondary,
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
                        ? const _NativeLyricsPane(
                            key: ValueKey<String>('native_lyrics_pane'),
                          )
                        : Center(
                            key: const ValueKey<String>('native_cover_pane'),
                            child: GestureDetector(
                              onTap: () {
                                WindChimeHaptics.tap();
                                ref
                                    .read(shellNavigationProvider.notifier)
                                    .setPlayerLyricsVisible(true);
                              },
                              child: NativeCoverArt(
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
                            color: NativeUiColors.textPrimary,
                          ),
                        ),
                        const SizedBox(height: 3),
                        Text(
                          artist,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 13.5,
                            color: NativeUiColors.textSecondary,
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
                    color: isFavorite ? accent : NativeUiColors.textSecondary,
                  ),
                ),
              ],
            ),

            const SizedBox(height: 8),

            // 4. Isolated 5Hz native Material 3 Slider progress bar
            _NativeProgressSection(
              onTapAudioBrief: () => _showAudioPipelineSheet(context),
            ),

            const SizedBox(height: 8),

            // 5. Transport controls with inline expanding Volume Bar (Native #3):
            //    Tapping Volume grows the slider smoothly leftward from the Volume icon,
            //    pushing Mode / Prev / Play / Next off to the left until only Volume remains;
            //    dragging shows a floating volume number bubble above the thumb!
            SizedBox(
              key: _transportRowKey,
              height: 64,
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final rowW = constraints.maxWidth;
                  const double volBtnW = 48.0;
                  final double sliderMaxW = math.max(0.0, rowW - volBtnW - 6.0);
                  final minV = _vol.min.toDouble();
                  final maxV = math.max(_vol.max, _vol.min + 1).toDouble();
                  final curRatio =
                      ((_vol.current.toDouble() - minV) / (maxV - minV)).clamp(
                        0.0,
                        1.0,
                      );

                  return AnimatedBuilder(
                    animation: _volCtrl,
                    builder: (context, transportChild) {
                      final t = _volCtrl.value.clamp(0.0, 1.0);
                      final sliderW = (sliderMaxW * t).clamp(0.0, sliderMaxW);
                      final double bubbleLeft =
                          (sliderW * curRatio - 20.0).clamp(
                            0.0,
                            math.max(0.0, sliderW - 40.0),
                          );

                      return Stack(
                        clipBehavior: Clip.none,
                        alignment: Alignment.centerRight,
                        children: [
                          // Left 4 transport controls pushed smoothly off to the left
                          // Mathematically symmetric 5-slot row keeps Play/Pause dead-center at rowW / 2!
                          Positioned(
                            left: 0,
                            right: volBtnW,
                            top: 0,
                            bottom: 0,
                            child: ClipRect(
                              child: IgnorePointer(
                                ignoring: t > 0.05,
                                child: Opacity(
                                  opacity: (1.0 - t * 1.35).clamp(0.0, 1.0),
                                  child: Transform.translate(
                                    offset: Offset(-t * (rowW - volBtnW), 0),
                                    child: OverflowBox(
                                      alignment: Alignment.centerLeft,
                                      minWidth: rowW,
                                      maxWidth: rowW,
                                      child: transportChild,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),

                          // Expanding Volume Slider anchored directly left of Volume icon
                          if (t > 0.01)
                            Positioned(
                              right: volBtnW + 4.0,
                              width: sliderW,
                              top: 0,
                              bottom: 0,
                              child: Stack(
                                clipBehavior: Clip.none,
                                alignment: Alignment.center,
                                children: [
                                  ClipRect(
                                    child: Opacity(
                                      opacity: ((t - 0.12) / 0.88).clamp(
                                        0.0,
                                        1.0,
                                      ),
                                      child: SizedBox(
                                        width: sliderMaxW,
                                        height: 44,
                                        child: SliderTheme(
                                          data: SliderTheme.of(context)
                                              .copyWith(
                                                trackHeight: 4.0,
                                                activeTrackColor: accent,
                                                inactiveTrackColor:
                                                    NativeUiColors
                                                        .surfaceHighlight,
                                                thumbColor:
                                                    NativeUiColors.textPrimary,
                                                thumbShape:
                                                    const RoundSliderThumbShape(
                                                      enabledThumbRadius: 7.5,
                                                    ),
                                                overlayShape:
                                                    const RoundSliderOverlayShape(
                                                      overlayRadius: 14,
                                                    ),
                                              ),
                                          child: Slider(
                                            value: _vol.current
                                                .toDouble()
                                                .clamp(minV, maxV),
                                            min: minV,
                                            max: maxV,
                                            onChangeStart: (_) {
                                              WindChimeHaptics.tick();
                                              setState(
                                                () => _draggingVolume = true,
                                              );
                                            },
                                            onChanged: (v) {
                                              final next = v.round();
                                              if (next == _vol.current) return;
                                              setState(
                                                () => _vol =
                                                    HardwareVolumeSnapshot(
                                                      min: _vol.min,
                                                      current: next,
                                                      max: _vol.max,
                                                      stepUnit: _vol.stepUnit,
                                                    ),
                                              );
                                              unawaited(
                                                WindChimePlatformBridge.instance
                                                    .setSystemVolume(next),
                                              );
                                            },
                                            onChangeEnd: (_) {
                                              setState(
                                                () => _draggingVolume = false,
                                              );
                                            },
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                  // Floating Volume Number Bubble while dragging!
                                  if (_draggingVolume && t > 0.7)
                                    Positioned(
                                      left: bubbleLeft,
                                      top: -30,
                                      child: IgnorePointer(
                                        child: Container(
                                          width: 40,
                                          height: 28,
                                          decoration: BoxDecoration(
                                            color: accent,
                                            borderRadius: BorderRadius.circular(
                                              14,
                                            ),
                                            boxShadow: const [
                                              BoxShadow(
                                                color: Color.fromRGBO(
                                                  0,
                                                  0,
                                                  0,
                                                  0.42,
                                                ),
                                                blurRadius: 8,
                                                offset: Offset(0, 3),
                                              ),
                                            ],
                                          ),
                                          alignment: Alignment.center,
                                          child: Text(
                                            '${_vol.current}',
                                            style: TextStyle(
                                              fontSize: 12.5,
                                              fontWeight: FontWeight.w700,
                                              color: onAccent,
                                              fontFeatures: const [
                                                FontFeature.tabularFigures(),
                                              ],
                                            ),
                                          ),
                                        ),
                                      ),
                                    ),
                                ],
                              ),
                            ),

                          // Anchored Volume Toggle Button on far right
                          Positioned(
                            right: 0,
                            top: 0,
                            bottom: 0,
                            width: volBtnW,
                            child: Center(
                              child: IconButton(
                                key: const ValueKey<String>(
                                  'native_player_volume_btn',
                                ),
                                tooltip: l10n.isEn ? 'Volume' : '音量',
                                onPressed: () {
                                  WindChimeHaptics.tap();
                                  _setVolumeExpanded(!_volumeExpanded);
                                },
                                icon: Icon(
                                  _vol.current <= _vol.min
                                      ? Icons.volume_off_rounded
                                      : Icons.volume_up_rounded,
                                  size: 24,
                                  color: _volumeExpanded
                                      ? accent
                                      : NativeUiColors.textSecondary,
                                ),
                              ),
                            ),
                          ),
                        ],
                      );
                    },
                    child: Row(
                      children: [
                        // Slot 1: Play mode (48px mirror of far-right Volume button)
                        SizedBox(
                          width: volBtnW,
                          child: Center(
                            child: IconButton(
                              tooltip: l10n.playModeLabel(playMode),
                              onPressed: () =>
                                  unawaited(_cyclePlayMode(playMode, l10n)),
                              icon: Icon(
                                _playModeIcon(playMode),
                                size: 24,
                                color: NativeUiColors.textSecondary,
                              ),
                            ),
                          ),
                        ),
                        // Slot 2: Previous track
                        Expanded(
                          child: Center(
                            child: IconButton.filledTonal(
                              tooltip: l10n.prevTrack,
                              iconSize: 28,
                              style: IconButton.styleFrom(
                                minimumSize: const Size(48, 48),
                                backgroundColor: NativeUiColors.surfaceElevated,
                                foregroundColor: NativeUiColors.textPrimary,
                              ),
                              onPressed: !hasTrack
                                  ? null
                                  : () {
                                      WindChimeHaptics.impact();
                                      ref
                                          .read(playbackProvider.notifier)
                                          .hintTrackSwitchDirection(-1);
                                      unawaited(rust_pb.prevTrack());
                                    },
                              icon: const Icon(Icons.skip_previous_rounded),
                            ),
                          ),
                        ),
                        // Slot 3: Play / Pause (dead-center at rowW / 2!)
                        SizedBox(
                          width: 64,
                          height: 64,
                          child: IconButton.filled(
                            key: const ValueKey<String>('native_player_play_btn'),
                            tooltip: isPlaying ? l10n.pause : l10n.play,
                            iconSize: 36,
                            style: IconButton.styleFrom(
                              minimumSize: const Size(64, 64),
                              backgroundColor: accent,
                              foregroundColor: onAccent,
                            ),
                            onPressed: !hasTrack
                                ? null
                                : () {
                                    WindChimeHaptics.impact();
                                    unawaited(rust_pb.togglePlayPause());
                                  },
                            icon: Icon(
                              isPlaying
                                  ? Icons.pause_rounded
                                  : Icons.play_arrow_rounded,
                            ),
                          ),
                        ),
                        // Slot 4: Next track
                        Expanded(
                          child: Center(
                            child: IconButton.filledTonal(
                              tooltip: l10n.nextTrack,
                              iconSize: 28,
                              style: IconButton.styleFrom(
                                minimumSize: const Size(48, 48),
                                backgroundColor: NativeUiColors.surfaceElevated,
                                foregroundColor: NativeUiColors.textPrimary,
                              ),
                              onPressed: !hasTrack
                                  ? null
                                  : () {
                                      WindChimeHaptics.impact();
                                      ref
                                          .read(playbackProvider.notifier)
                                          .hintTrackSwitchDirection(1);
                                      unawaited(rust_pb.nextTrack());
                                    },
                              icon: const Icon(Icons.skip_next_rounded),
                            ),
                          ),
                        ),
                        // Slot 5: Phantom 48px spacer matching far-right anchored Volume button
                        const SizedBox(width: volBtnW),
                      ],
                    ),
                  );
                },
              ),
            ),
          ],
        ),
      ),
      ),
    );
  }
}

/// Isolated 5Hz progress consumer so 200ms position ticks NEVER rebuild the cover or buttons!
class _NativeProgressSection extends ConsumerStatefulWidget {
  const _NativeProgressSection({required this.onTapAudioBrief});

  final VoidCallback onTapAudioBrief;

  @override
  ConsumerState<_NativeProgressSection> createState() =>
      _NativeProgressSectionState();
}

class _NativeProgressSectionState
    extends ConsumerState<_NativeProgressSection> {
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
                  color: NativeUiColors.textSecondary,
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
                          color: NativeUiColors.textMuted,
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
                  color: NativeUiColors.textSecondary,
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

/// Lightweight zero-blur synced lyrics pane for `native_ui`.
class _NativeLyricsPane extends ConsumerStatefulWidget {
  const _NativeLyricsPane({super.key});

  @override
  ConsumerState<_NativeLyricsPane> createState() => _NativeLyricsPaneState();
}

class _NativeLyricsPaneState extends ConsumerState<_NativeLyricsPane> {
  final ScrollController _scrollController = ScrollController();
  int _lastActiveIdx = -1;
  int? _lastTrackId;
  double _lastFontSize = -1;
  bool _hasPerformedInitialScroll = false;

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  int _findActiveIndex(List<LyricLineDto> lines, int posMs) {
    if (lines.isEmpty) return -1;
    int active = -1;
    bool hasAnyTimestamp = false;
    for (int i = 0; i < lines.length; i++) {
      final t = lines[i].timeMs?.toInt();
      if (t == null) continue;
      hasAnyTimestamp = true;
      if (t <= posMs + 150) {
        active = i;
      } else {
        break;
      }
    }
    return hasAnyTimestamp ? active : -1;
  }

  /// Computes exact cumulative Y offsets for every lyric row using `TextPainter`
  /// so active-line centering NEVER drifts off-screen on wrapped/translated lines!
  List<double> _measureRowTops({
    required List<LyricLineDto> lines,
    required double maxWidth,
    required double fontSize,
    required TextScaler textScaler,
    required TextDirection textDirection,
    required TextStyle baseStyle,
  }) {
    final tops = List<double>.filled(lines.length + 1, 0.0);
    final usableW = math.max(80.0, maxWidth - 28.0);
    double cursor = 48.0; // matches top ListView padding
    for (int i = 0; i < lines.length; i++) {
      tops[i] = cursor;
      final line = lines[i];
      final mainPainter = TextPainter(
        text: TextSpan(
          text: line.text,
          style: baseStyle.copyWith(
            fontSize: fontSize + 1.0,
            fontWeight: FontWeight.w600,
            height: 1.35,
          ),
        ),
        textAlign: TextAlign.center,
        textDirection: textDirection,
        textScaler: textScaler,
      )..layout(maxWidth: usableW);
      double rowH = mainPainter.height + 20.0; // vertical padding (10 + 10)
      if (line.translation != null && line.translation!.trim().isNotEmpty) {
        final trPainter = TextPainter(
          text: TextSpan(
            text: line.translation!.trim(),
            style: baseStyle.copyWith(
              fontSize: math.max(11.0, fontSize - 2.5),
              height: 1.3,
            ),
          ),
          textAlign: TextAlign.center,
          textDirection: textDirection,
          textScaler: textScaler,
        )..layout(maxWidth: usableW);
        rowH += 4.0 + trPainter.height;
      }
      cursor += rowH + 4.0; // inter-row spacing
    }
    tops[lines.length] = cursor;
    return tops;
  }

  void _scheduleCenterScroll({
    required int activeIdx,
    required List<double> rowTops,
    required bool jumpImmediate,
  }) {
    if (activeIdx < 0 || activeIdx + 1 >= rowTops.length) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scrollController.hasClients) return;
      final viewport = _scrollController.position.viewportDimension;
      final maxScroll = _scrollController.position.maxScrollExtent;
      final rowMid = (rowTops[activeIdx] + rowTops[activeIdx + 1]) * 0.5;
      final target = (rowMid - viewport * 0.40).clamp(0.0, maxScroll);
      if (jumpImmediate) {
        _scrollController.jumpTo(target);
      } else {
        unawaited(
          _scrollController.animateTo(
            target,
            duration: const Duration(milliseconds: 240),
            curve: Curves.easeOutCubic,
          ),
        );
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final lyricsState = ref.watch(trackLyricsProvider);
    final posMs = ref.watch(
      playbackPositionProvider.select((s) => s.positionMs),
    );
    final fontSize = ref.watch(uiPrefsProvider.select((s) => s.lyricsFontSize));
    final priority = ref.watch(uiPrefsProvider.select((s) => s.lyricsPriority));
    final l10n = ref.watch(windChimeL10nProvider);
    final accent = Theme.of(context).colorScheme.primary;

    final data = lyricsState.data;
    final lines = data?.lines ?? const <LyricLineDto>[];
    final activeIdx = _findActiveIndex(lines, posMs);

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
                color: NativeUiColors.textSecondary,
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
                        color: NativeUiColors.textSecondary,
                      ),
                    ),
                  ),
                )
              : LayoutBuilder(
                  builder: (context, constraints) {
                    final rowTops = _measureRowTops(
                      lines: lines,
                      maxWidth: constraints.maxWidth,
                      fontSize: fontSize,
                      textScaler: MediaQuery.textScalerOf(context),
                      textDirection: Directionality.of(context),
                      baseStyle: DefaultTextStyle.of(context).style,
                    );

                    final trackChanged = _lastTrackId != data?.trackId;
                    final fontChanged = (_lastFontSize - fontSize).abs() > 0.1;
                    final idxChanged = activeIdx != _lastActiveIdx;
                    if (activeIdx >= 0 &&
                        (!_hasPerformedInitialScroll ||
                            trackChanged ||
                            fontChanged ||
                            idxChanged)) {
                      final jumpImmediate =
                          !_hasPerformedInitialScroll ||
                          trackChanged ||
                          fontChanged;
                      _hasPerformedInitialScroll = true;
                      _lastTrackId = data?.trackId;
                      _lastFontSize = fontSize;
                      _lastActiveIdx = activeIdx;
                      _scheduleCenterScroll(
                        activeIdx: activeIdx,
                        rowTops: rowTops,
                        jumpImmediate: jumpImmediate,
                      );
                    }

                    return GestureDetector(
                      key: const ValueKey<String>('native_lyrics_tap_outside'),
                      behavior: HitTestBehavior.translucent,
                      onTap: () {
                        WindChimeHaptics.tap();
                        ref
                            .read(shellNavigationProvider.notifier)
                            .setPlayerLyricsVisible(false);
                      },
                      child: ListView.builder(
                        controller: _scrollController,
                        padding: const EdgeInsets.symmetric(vertical: 48),
                        itemCount: lines.length,
                        itemBuilder: (context, index) {
                          final line = lines[index];
                          final isActive = index == activeIdx;
                          final lineMs = line.timeMs?.toInt();
                          return Padding(
                            padding: const EdgeInsets.symmetric(vertical: 2),
                            child: Center(
                              child: InkWell(
                                borderRadius: BorderRadius.circular(12),
                                onTap: lineMs == null
                                    ? () {
                                        WindChimeHaptics.tap();
                                        ref
                                            .read(
                                              shellNavigationProvider.notifier,
                                            )
                                            .setPlayerLyricsVisible(false);
                                      }
                                    : () {
                                        WindChimeHaptics.tap();
                                        unawaited(
                                          ref
                                              .read(engineControllerProvider)
                                              .seekAndSync(lineMs),
                                        );
                                      },
                                child: AnimatedContainer(
                                  duration: const Duration(milliseconds: 180),
                                  curve: Curves.easeOut,
                                  padding: const EdgeInsets.symmetric(
                                    vertical: 10,
                                    horizontal: 14,
                                  ),
                                  decoration: BoxDecoration(
                                    borderRadius: BorderRadius.circular(12),
                                    color: isActive
                                        ? accent.withValues(alpha: 0.14)
                                        : Colors.transparent,
                                  ),
                                  child: Column(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Text(
                                        line.text,
                                        textAlign: TextAlign.center,
                                        style: TextStyle(
                                          fontSize: isActive
                                              ? fontSize + 2.0
                                              : fontSize,
                                          height: 1.35,
                                          fontWeight: isActive
                                              ? FontWeight.w700
                                              : FontWeight.w400,
                                          color: isActive
                                              ? accent
                                              : NativeUiColors.textSecondary,
                                        ),
                                      ),
                                      if (line.translation != null &&
                                          line.translation!
                                              .trim()
                                              .isNotEmpty) ...[
                                        const SizedBox(height: 4),
                                        Text(
                                          line.translation!.trim(),
                                          textAlign: TextAlign.center,
                                          style: TextStyle(
                                            fontSize: math.max(
                                              11.0,
                                              fontSize - 2.5,
                                            ),
                                            height: 1.3,
                                            color: isActive
                                                ? NativeUiColors.textPrimary
                                                : NativeUiColors.textMuted,
                                          ),
                                        ),
                                      ],
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          );
                        },
                      ),
                    );
                  },
                ),
        ),
      ],
    );
  }
}

class _NativeSleepTimerSheet extends ConsumerStatefulWidget {
  const _NativeSleepTimerSheet();

  @override
  ConsumerState<_NativeSleepTimerSheet> createState() =>
      _NativeSleepTimerSheetState();
}

class _NativeSleepTimerSheetState
    extends ConsumerState<_NativeSleepTimerSheet> {
  static const List<int> _presets = [10, 15, 30, 45, 60, 90];
  int _hours = 0;
  int _minutes = 30;

  @override
  void initState() {
    super.initState();
    final timer = ref.read(sleepTimerProvider);
    if (timer.active && timer.remainingSec > 0) {
      _hours = (timer.remainingSec ~/ 3600).clamp(0, 23);
      _minutes = ((timer.remainingSec % 3600) ~/ 60).clamp(0, 59);
    }
  }

  void _stepHours(int delta) {
    WindChimeHaptics.tick();
    setState(() => _hours = (_hours + delta).clamp(0, 23));
  }

  void _stepMinutes(int delta) {
    WindChimeHaptics.tick();
    setState(() {
      int nextMin = _minutes + delta;
      if (nextMin < 0) {
        if (_hours > 0) {
          _hours -= 1;
          _minutes = 59;
        } else {
          _minutes = 0;
        }
      } else if (nextMin > 59) {
        if (_hours < 23) {
          _hours += 1;
          _minutes = 0;
        } else {
          _minutes = 59;
        }
      } else {
        _minutes = nextMin;
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final timerState = ref.watch(sleepTimerProvider);
    final stopAfterCurrent = ref.watch(
      uiPrefsProvider.select((s) => s.sleepStopAfterCurrent),
    );
    final l10n = ref.watch(windChimeL10nProvider);
    final accent = Theme.of(context).colorScheme.primary;
    final totalMinutes = _hours * 60 + _minutes;

    Widget customStepper({
      required String keyPrefix,
      required int value,
      required String unit,
      required VoidCallback onMinus,
      required VoidCallback onPlus,
    }) {
      return Expanded(
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            IconButton.filledTonal(
              key: ValueKey<String>('${keyPrefix}_minus'),
              visualDensity: VisualDensity.compact,
              constraints: const BoxConstraints.tightFor(width: 34, height: 34),
              padding: EdgeInsets.zero,
              style: IconButton.styleFrom(
                backgroundColor: NativeUiColors.surfaceElevated,
                foregroundColor: NativeUiColors.textPrimary,
              ),
              onPressed: onMinus,
              icon: const Icon(Icons.remove_rounded, size: 18),
            ),
            const SizedBox(width: 6),
            Text(
              '${value.toString().padLeft(2, '0')} $unit',
              style: const TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w700,
                color: NativeUiColors.textPrimary,
                fontFeatures: [FontFeature.tabularFigures()],
              ),
            ),
            const SizedBox(width: 6),
            IconButton.filledTonal(
              key: ValueKey<String>('${keyPrefix}_plus'),
              visualDensity: VisualDensity.compact,
              constraints: const BoxConstraints.tightFor(width: 34, height: 34),
              padding: EdgeInsets.zero,
              style: IconButton.styleFrom(
                backgroundColor: NativeUiColors.surfaceElevated,
                foregroundColor: NativeUiColors.textPrimary,
              ),
              onPressed: onPlus,
              icon: const Icon(Icons.add_rounded, size: 18),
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
              l10n.sleepTimer,
              style: const TextStyle(
                fontSize: 17,
                fontWeight: FontWeight.w700,
                color: NativeUiColors.textPrimary,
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
                    selected: totalMinutes == m,
                    onSelected: (_) {
                      WindChimeHaptics.tap();
                      setState(() {
                        _hours = m ~/ 60;
                        _minutes = m % 60;
                      });
                    },
                  ),
              ],
            ),
            const SizedBox(height: 12),
            // Custom hours & minutes selector (`简约 #2`)
            Container(
              key: const ValueKey<String>('native_timer_custom_box'),
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
              decoration: BoxDecoration(
                color: NativeUiColors.surface,
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: NativeUiColors.divider, width: 0.8),
              ),
              child: Row(
                children: [
                  customStepper(
                    keyPrefix: 'native_timer_hour',
                    value: _hours,
                    unit: l10n.isEn ? 'h' : '时',
                    onMinus: () => _stepHours(-1),
                    onPlus: () => _stepHours(1),
                  ),
                  Container(
                    width: 1,
                    height: 24,
                    color: NativeUiColors.divider,
                  ),
                  customStepper(
                    keyPrefix: 'native_timer_min',
                    value: _minutes,
                    unit: l10n.isEn ? 'm' : '分',
                    onMinus: () => _stepMinutes(-1),
                    onPlus: () => _stepMinutes(1),
                  ),
                ],
              ),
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
                    onPressed: totalMinutes <= 0
                        ? null
                        : () {
                            WindChimeHaptics.tap();
                            unawaited(
                              rust_pb.setSleepTimer(
                                durationSec: totalMinutes * 60,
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

class _NativeAudioPipelineSheet extends ConsumerWidget {
  const _NativeAudioPipelineSheet();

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
              '${formatNativeAudioTag(sampleRateHz: track.sampleRateHz, bitDepth: track.bitDepth, formatName: '')} · '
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
          color: NativeUiColors.surface,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: NativeUiColors.divider, width: 0.8),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '$idx.',
              style: const TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w700,
                color: NativeUiColors.textSecondary,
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
                      color: NativeUiColors.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    detail,
                    style: const TextStyle(
                      fontSize: 12,
                      color: NativeUiColors.textSecondary,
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
                color: NativeUiColors.textPrimary,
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
