import 'dart:async';
import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:windchime/core/l10n/windchime_l10n.dart';
import 'package:windchime/core/platform/platform_bridge.dart';
import 'package:windchime/core/platform/windchime_haptics.dart';
import 'package:windchime/core/state/navigation_state.dart';
import 'package:windchime/core/state/windchime_state.dart';
import 'package:windchime/src/rust/api/commands/playback.dart' as rust_pb;
import 'package:windchime/src/rust/api/dto.dart';
import 'package:windchime/ui/agile_ui/agile_ui_theme.dart';
import 'package:windchime/ui/fluid_ui/theme/windchime_motion.dart';
import 'package:windchime/ui/fluid_ui/widgets/racing_chevrons.dart';

/// Fullscreen Player Overlay for `agile_ui` (灵动) with TRUE seamless one-shot morph
/// (`一镜到底`):
///
/// - The circular mini-disc cover smoothly morphs & lifts straight from [sourceCoverRect]
///   into the upper-middle rounded-`26` hero cover (`targetCoverRect`).
/// - The white Play/Pause icon simultaneously detaches and glides from the mini-disc center
///   down into the center of the lower 5-control transport row while growing from `22px` to
///   `48px` (borderless white icon — NO circular white backdrop).
/// - Top bar exposes Collapse (`⌄`), Sleep Timer (with live badge), Lyrics toggle, and inline
///   expandable Volume control directly (ZERO `⋮` overflow menu button).
/// - Audio processing signal path (`44.1kHz 16bit >>> Output`) sits directly below the progress
///   bar and opens the 4-stage PowerAmp-style detail sheet on tap/long-press.
class AgilePlayerOverlay extends ConsumerStatefulWidget {
  const AgilePlayerOverlay({
    super.key,
    required this.animation,
    required this.sourceCoverRect,
    required this.onClose,
    required this.onOpenQueue,
  });

  final Animation<double> animation;
  final Rect? sourceCoverRect;
  final VoidCallback onClose;
  final VoidCallback onOpenQueue;

  @override
  ConsumerState<AgilePlayerOverlay> createState() => _AgilePlayerOverlayState();
}

class _AgilePlayerOverlayState extends ConsumerState<AgilePlayerOverlay> {
  bool _volumeBarOpen = false;
  HardwareVolumeSnapshot _vol = const HardwareVolumeSnapshot(
    min: 0,
    current: 8,
    max: 15,
  );
  StreamSubscription<HardwareVolumeSnapshot>? _volSub;

  @override
  void initState() {
    super.initState();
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
    super.dispose();
  }

  Future<void> _refreshVolume() async {
    final snap = await WindChimePlatformBridge.instance.getSystemVolume();
    if (mounted) setState(() => _vol = snap);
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
      PlayModeDto.sequential => Icons.playlist_play_rounded,
    };
  }

  void _openSleepTimerSheet() {
    WindChimeHaptics.tap();
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (_) => const _AgileSleepTimerSheet(),
    );
  }

  void _openPipelineSheet() {
    WindChimeHaptics.tap();
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (_) => const _AgileAudioPipelineSheet(),
    );
  }

  @override
  Widget build(BuildContext context) {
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
    final timerState = ref.watch(sleepTimerProvider);
    final l10n = ref.watch(windChimeL10nProvider);
    final accent = Theme.of(context).colorScheme.primary;

    final hasTrack = track != null;
    final title = track?.title ?? l10n.unknownTrack;
    final artist = hasTrack
        ? l10n.localizeArtist(track.artistDisplay)
        : l10n.unknownArtist;

    return LayoutBuilder(
      builder: (context, constraints) {
        final w = constraints.maxWidth;
        final h = constraints.maxHeight;
        final media = MediaQuery.of(context);
        final topPad = math.max(media.padding.top, 34.0);
        final bottomPad = media.padding.bottom;

        // Deterministic layout coordinates shared by BOTH resting UI and 1-shot morph!
        // Cover sits clearly in the upper-middle; controls sit generously lower.
        const double headerH = 48.0;
        final double headerTop = topPad + 6.0;
        final double headerBottom = headerTop + headerH;

        const double pipelineH = 34.0;
        const double progressH = 32.0;
        const double transportH = 72.0;
        const double titleBlockH = 56.0;
        final double bottomSafe = bottomPad + 22.0;

        // Compute exact lower stack Y coordinates from bottom up
        final double pipelineTop = h - bottomSafe - pipelineH;
        final double progressTop = pipelineTop - 14.0 - progressH;
        final double transportTop = progressTop - 22.0 - transportH;
        final double titleTop = transportTop - 22.0 - titleBlockH;

        // Available vertical space for cover/lyrics stage in upper-middle
        final double stageTop = headerBottom + 8.0;
        final double stageAvailH = math.max(160.0, titleTop - 18.0 - stageTop);
        final double coverSize = math
            .min(w - 52.0, math.min(w * 0.78, stageAvailH * 0.90))
            .clamp(160.0, 344.0);
        // Slightly upper-biased centering inside the upper stage
        final double coverTop =
            stageTop + math.max(4.0, (stageAvailH - coverSize) * 0.40);
        final Rect targetCoverRect = Rect.fromLTWH(
          (w - coverSize) * 0.5,
          coverTop,
          coverSize,
          coverSize,
        );
        final Offset targetPlayCenter = Offset(
          w * 0.5,
          transportTop + transportH * 0.5,
        );

        final Rect sourceCoverRect =
            widget.sourceCoverRect ??
            Rect.fromCenter(
              center: Offset(w - 41.0, h - bottomPad - 43.0),
              width: 52.0,
              height: 52.0,
            );
        final Offset sourcePlayCenter = sourceCoverRect.center;

        return AnimatedBuilder(
          animation: widget.animation,
          builder: (context, _) {
            final rawT = widget.animation.value.clamp(0.0, 1.0);
            final curvedT = AgileUiMotion.playerOverlayCurve.transform(rawT);
            final bool settled = rawT >= 0.998;
            final double bgOpacity = Curves.easeOutCubic.transform(
              (rawT / 0.72).clamp(0.0, 1.0),
            );
            final double chromeOpacity = Curves.easeOut.transform(
              ((rawT - 0.22) / 0.78).clamp(0.0, 1.0),
            );
            final double chromeSlideY = (1.0 - curvedT) * 16.0;

            final Rect heroCoverRect =
                Rect.lerp(sourceCoverRect, targetCoverRect, curvedT) ??
                targetCoverRect;
            final double heroCoverRadius =
                lerpDouble(sourceCoverRect.width * 0.5, 26.0, curvedT) ?? 26.0;
            final double heroDarken =
                lerpDouble(0.28, 0.0, (curvedT * 1.45).clamp(0.0, 1.0)) ?? 0.0;

            final Offset heroPlayPos =
                Offset.lerp(sourcePlayCenter, targetPlayCenter, curvedT) ??
                targetPlayCenter;
            final double heroPlaySize = lerpDouble(22.0, 48.0, curvedT) ?? 48.0;

            return Stack(
              fit: StackFit.expand,
              children: [
                // 1. Pure black canvas fading in smoothly behind flying hero elements
                Positioned.fill(
                  child: Opacity(
                    opacity: bgOpacity,
                    child: const ColoredBox(color: AgileUiColors.bg),
                  ),
                ),

                // 2. Surrounding Player Chrome (Header, Title, Controls, Progress, Audio Pipeline)
                Positioned.fill(
                  child: Opacity(
                    opacity: chromeOpacity,
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        // Top Bar: Collapse left | Sleep Timer, Lyrics, Volume right (ZERO ⋮ menu!)
                        Positioned(
                          left: 14,
                          right: 14,
                          top: headerTop,
                          height: headerH,
                          child: Row(
                            children: [
                              AgileIconButton(
                                key: const ValueKey<String>(
                                  'agile_player_close',
                                ),
                                icon: Icons.keyboard_arrow_down_rounded,
                                iconSize: 28,
                                semanticLabel: l10n.back,
                                onTap: () {
                                  WindChimeHaptics.tap();
                                  setState(() => _volumeBarOpen = false);
                                  widget.onClose();
                                },
                              ),
                              const Spacer(),
                              // Directly exposed Sleep Timer (with live countdown badge)
                              GestureDetector(
                                key: const ValueKey<String>(
                                  'agile_player_timer_btn',
                                ),
                                behavior: HitTestBehavior.opaque,
                                onTap: _openSleepTimerSheet,
                                child: AnimatedContainer(
                                  duration: const Duration(milliseconds: 180),
                                  height: 36,
                                  padding: EdgeInsets.symmetric(
                                    horizontal: timerState.active ? 10 : 8,
                                  ),
                                  decoration: BoxDecoration(
                                    borderRadius: BorderRadius.circular(999),
                                    color: timerState.active
                                        ? accent.withValues(alpha: 0.16)
                                        : Colors.transparent,
                                  ),
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Icon(
                                        timerState.active
                                            ? Icons.timer_rounded
                                            : Icons.timer_outlined,
                                        size: 21,
                                        color: timerState.active
                                            ? accent
                                            : AgileUiColors.textSub,
                                      ),
                                      if (timerState.active) ...[
                                        const SizedBox(width: 5),
                                        Text(
                                          (timerState.stopAfterCurrent &&
                                                  timerState.remainingSec == 0)
                                              ? (l10n.isEn ? 'End' : '末曲')
                                              : formatDurationMs(
                                                  timerState.remainingSec *
                                                      1000,
                                                ),
                                          style: TextStyle(
                                            fontSize: 11.5,
                                            fontWeight: FontWeight.w600,
                                            color: accent,
                                            fontFeatures: const [
                                              FontFeature.tabularFigures(),
                                            ],
                                          ),
                                        ),
                                      ],
                                    ],
                                  ),
                                ),
                              ),
                              const SizedBox(width: 4),
                              // Directly exposed Lyrics icon
                              AgileIconButton(
                                key: const ValueKey<String>(
                                  'agile_player_lyrics_btn',
                                ),
                                size: 40,
                                iconSize: 21,
                                icon: showLyrics
                                    ? Icons.lyrics_rounded
                                    : Icons.lyrics_outlined,
                                color: showLyrics
                                    ? accent
                                    : AgileUiColors.textSub,
                                semanticLabel: l10n.isEn ? 'Lyrics' : '歌词',
                                onTap: () {
                                  WindChimeHaptics.tap();
                                  ref
                                      .read(shellNavigationProvider.notifier)
                                      .setPlayerLyricsVisible(!showLyrics);
                                },
                              ),
                              const SizedBox(width: 2),
                              // Directly exposed Volume button (toggles inline sleek volume bar)
                              AgileIconButton(
                                key: const ValueKey<String>(
                                  'agile_player_volume_btn',
                                ),
                                size: 40,
                                iconSize: 22,
                                icon: _vol.current <= _vol.min
                                    ? Icons.volume_off_rounded
                                    : Icons.volume_up_rounded,
                                color: _volumeBarOpen
                                    ? accent
                                    : AgileUiColors.textSub,
                                semanticLabel: l10n.isEn ? 'Volume' : '音量',
                                onTap: () {
                                  WindChimeHaptics.tap();
                                  unawaited(_refreshVolume());
                                  setState(
                                    () => _volumeBarOpen = !_volumeBarOpen,
                                  );
                                },
                              ),
                            ],
                          ),
                        ),

                        // Settled Cover / Lyrics Interactive Stage (hidden during flight so Hero owns Cover!)
                        if (settled)
                          Positioned(
                            left: showLyrics ? 24 : targetCoverRect.left,
                            right: showLyrics ? 24 : null,
                            top: showLyrics ? stageTop : targetCoverRect.top,
                            width: showLyrics ? null : targetCoverRect.width,
                            height: showLyrics
                                ? stageAvailH
                                : targetCoverRect.height,
                            child: AnimatedSwitcher(
                              duration: const Duration(milliseconds: 220),
                              switchInCurve: Curves.easeOut,
                              switchOutCurve: Curves.easeIn,
                              child: showLyrics
                                  ? const _AgileLyricsPane(
                                      key: ValueKey<String>('agile_lyrics_box'),
                                    )
                                  : GestureDetector(
                                      key: const ValueKey<String>(
                                        'agile_cover_box',
                                      ),
                                      onTap: () {
                                        WindChimeHaptics.tap();
                                        ref
                                            .read(
                                              shellNavigationProvider.notifier,
                                            )
                                            .setPlayerLyricsVisible(true);
                                      },
                                      onVerticalDragEnd: (details) {
                                        if ((details.primaryVelocity ?? 0) >
                                            360) {
                                          WindChimeHaptics.tap();
                                          widget.onClose();
                                        }
                                      },
                                      child: AgileCoverBox(
                                        coverPath: coverPath,
                                        size: targetCoverRect.width,
                                        borderRadius: 26,
                                        cacheWidth: 720,
                                        placeholderIconSize: 56,
                                        shadows: const [
                                          BoxShadow(
                                            color: Color.fromRGBO(
                                              0,
                                              0,
                                              0,
                                              0.65,
                                            ),
                                            offset: Offset(0, 22),
                                            blurRadius: 64,
                                          ),
                                        ],
                                      ),
                                    ),
                            ),
                          ),

                        // Inline floating Volume Slider capsule when Volume icon is toggled open
                        Positioned(
                          left: 22,
                          right: 22,
                          top: headerBottom + 4,
                          child: IgnorePointer(
                            ignoring: !_volumeBarOpen,
                            child: AnimatedOpacity(
                              opacity: _volumeBarOpen ? 1.0 : 0.0,
                              duration: const Duration(milliseconds: 180),
                              curve: Curves.easeOutCubic,
                              child: AnimatedSlide(
                                offset: _volumeBarOpen
                                    ? Offset.zero
                                    : const Offset(0, -0.25),
                                duration: const Duration(milliseconds: 200),
                                curve: Curves.easeOutCubic,
                                child: Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 14,
                                    vertical: 4,
                                  ),
                                  decoration: BoxDecoration(
                                    color: AgileUiColors.menuBg,
                                    borderRadius: BorderRadius.circular(18),
                                    border: Border.all(
                                      color: AgileUiColors.line,
                                      width: 1.0,
                                    ),
                                    boxShadow: const [
                                      BoxShadow(
                                        color: Color.fromRGBO(0, 0, 0, 0.55),
                                        blurRadius: 24,
                                        offset: Offset(0, 8),
                                      ),
                                    ],
                                  ),
                                  child: Row(
                                    children: [
                                      const Icon(
                                        Icons.volume_down_rounded,
                                        size: 18,
                                        color: AgileUiColors.textSub,
                                      ),
                                      Expanded(
                                        child: SliderTheme(
                                          data: SliderTheme.of(context)
                                              .copyWith(
                                                trackHeight: 3.0,
                                                activeTrackColor: accent,
                                                inactiveTrackColor:
                                                    AgileUiColors.surfaceActive,
                                                thumbColor: AgileUiColors.text,
                                                thumbShape:
                                                    const RoundSliderThumbShape(
                                                      enabledThumbRadius: 6.5,
                                                    ),
                                                overlayShape:
                                                    const RoundSliderOverlayShape(
                                                      overlayRadius: 14,
                                                    ),
                                              ),
                                          child: Slider(
                                            value: _vol.current
                                                .toDouble()
                                                .clamp(
                                                  _vol.min.toDouble(),
                                                  math
                                                      .max(
                                                        _vol.max,
                                                        _vol.min + 1,
                                                      )
                                                      .toDouble(),
                                                ),
                                            min: _vol.min.toDouble(),
                                            max: math
                                                .max(_vol.max, _vol.min + 1)
                                                .toDouble(),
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
                                          ),
                                        ),
                                      ),
                                      SizedBox(
                                        width: 34,
                                        child: Text(
                                          '${_vol.current}',
                                          textAlign: TextAlign.right,
                                          style: const TextStyle(
                                            fontSize: 12,
                                            fontWeight: FontWeight.w600,
                                            color: AgileUiColors.textSub,
                                            fontFeatures: [
                                              FontFeature.tabularFigures(),
                                            ],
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

                        // Title & Artist
                        Positioned(
                          left: 28,
                          right: 28,
                          top: titleTop + chromeSlideY,
                          height: titleBlockH,
                          child: Column(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              Text(
                                title,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                textAlign: TextAlign.center,
                                style: const TextStyle(
                                  fontSize: 22,
                                  fontWeight: FontWeight.w600,
                                  height: 1.25,
                                  color: AgileUiColors.text,
                                ),
                              ),
                              const SizedBox(height: 5),
                              Text(
                                artist,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                textAlign: TextAlign.center,
                                style: const TextStyle(
                                  fontSize: 13.5,
                                  color: AgileUiColors.textSub,
                                ),
                              ),
                            ],
                          ),
                        ),

                        // 5-Control Transport Row (center Play/Pause is LARGE & BORDERLESS!)
                        Positioned(
                          left: 22,
                          right: 22,
                          top: transportTop + chromeSlideY,
                          height: transportH,
                          child: Center(
                            child: ConstrainedBox(
                              constraints: const BoxConstraints(maxWidth: 388),
                              child: Row(
                                mainAxisAlignment:
                                    MainAxisAlignment.spaceBetween,
                                children: [
                                  AgileIconButton(
                                    size: 46,
                                    iconSize: 24,
                                    icon: _playModeIcon(playMode),
                                    semanticLabel: l10n.playModeLabel(playMode),
                                    onTap: () => unawaited(
                                      _cyclePlayMode(playMode, l10n),
                                    ),
                                  ),
                                  AgileIconButton(
                                    size: 48,
                                    iconSize: 32,
                                    icon: Icons.skip_previous_rounded,
                                    semanticLabel: l10n.prevTrack,
                                    onTap: !hasTrack
                                        ? null
                                        : () {
                                            WindChimeHaptics.impact();
                                            ref
                                                .read(playbackProvider.notifier)
                                                .hintTrackSwitchDirection(-1);
                                            unawaited(rust_pb.prevTrack());
                                          },
                                  ),
                                  // Large borderless Play/Pause (invisible while airborne Hero flies in!)
                                  Opacity(
                                    opacity: settled ? 1.0 : 0.0,
                                    child: _AgileMainPlayButton(
                                      isPlaying: isPlaying,
                                      enabled: hasTrack,
                                      onTap: () {
                                        WindChimeHaptics.impact();
                                        unawaited(rust_pb.togglePlayPause());
                                      },
                                    ),
                                  ),
                                  AgileIconButton(
                                    size: 48,
                                    iconSize: 32,
                                    icon: Icons.skip_next_rounded,
                                    semanticLabel: l10n.nextTrack,
                                    onTap: !hasTrack
                                        ? null
                                        : () {
                                            WindChimeHaptics.impact();
                                            ref
                                                .read(playbackProvider.notifier)
                                                .hintTrackSwitchDirection(1);
                                            unawaited(rust_pb.nextTrack());
                                          },
                                  ),
                                  AgileIconButton(
                                    size: 46,
                                    iconSize: 25,
                                    icon: Icons.favorite_rounded,
                                    color: isFavorite
                                        ? accent
                                        : AgileUiColors.text,
                                    semanticLabel: isFavorite
                                        ? l10n.unlike
                                        : l10n.like,
                                    onTap: !hasTrack
                                        ? null
                                        : () {
                                            WindChimeHaptics.tap();
                                            unawaited(
                                              ref
                                                  .read(
                                                    engineControllerProvider,
                                                  )
                                                  .toggleCurrentFavorite(),
                                            );
                                          },
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),

                        // Isolated 5Hz Hairline Progress Bar
                        Positioned(
                          left: 24,
                          right: 24,
                          top: progressTop + chromeSlideY,
                          height: progressH,
                          child: Center(
                            child: ConstrainedBox(
                              constraints: const BoxConstraints(maxWidth: 388),
                              child: const _AgileHairlineProgressBar(),
                            ),
                          ),
                        ),

                        // Directly Exposed Audio Signal Path below Progress Bar (Agile #5!)
                        Positioned(
                          left: 24,
                          right: 24,
                          top: pipelineTop + chromeSlideY,
                          height: pipelineH,
                          child: Center(
                            child: _AgileInlineAudioPipelineBar(
                              onOpenDetail: _openPipelineSheet,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),

                // 3. Flying Hero Album Cover (一镜到底: circle mini-disc <-> rounded-26 upper cover)
                if (!settled && rawT > 0.001)
                  Positioned.fromRect(
                    rect: heroCoverRect,
                    child: IgnorePointer(
                      child: AgileCoverBox(
                        coverPath: coverPath,
                        size: heroCoverRect.width,
                        borderRadius: heroCoverRadius,
                        cacheWidth: 720,
                        placeholderIconSize:
                            lerpDouble(18.0, 56.0, curvedT) ?? 36.0,
                        darkenOverlay: heroDarken,
                        shadows: [
                          BoxShadow(
                            color: Color.fromRGBO(0, 0, 0, 0.55 * curvedT),
                            offset: Offset(0, 22 * curvedT),
                            blurRadius: 64 * curvedT,
                          ),
                        ],
                      ),
                    ),
                  ),

                // 4. Flying Hero White Play/Pause Icon (一镜到底: disc 22px <-> transport 48px)
                if (!settled && rawT > 0.001)
                  Positioned(
                    left: heroPlayPos.dx - heroPlaySize * 0.65,
                    top: heroPlayPos.dy - heroPlaySize * 0.65,
                    width: heroPlaySize * 1.3,
                    height: heroPlaySize * 1.3,
                    child: IgnorePointer(
                      child: Center(
                        child: Icon(
                          isPlaying
                              ? Icons.pause_rounded
                              : Icons.play_arrow_rounded,
                          size: heroPlaySize,
                          color: Colors.white,
                          shadows: [
                            Shadow(
                              color: Color.fromRGBO(
                                0,
                                0,
                                0,
                                0.55 * (1.0 - curvedT),
                              ),
                              offset: const Offset(0, 1),
                              blurRadius: 3,
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
              ],
            );
          },
        );
      },
    );
  }
}

/// Large borderless white Play/Pause icon (NO white circular backdrop — Agile #4).
class _AgileMainPlayButton extends StatefulWidget {
  const _AgileMainPlayButton({
    required this.isPlaying,
    required this.enabled,
    required this.onTap,
  });

  final bool isPlaying;
  final bool enabled;
  final VoidCallback onTap;

  @override
  State<_AgileMainPlayButton> createState() => _AgileMainPlayButtonState();
}

class _AgileMainPlayButtonState extends State<_AgileMainPlayButton> {
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      key: const ValueKey<String>('agile_player_play_btn'),
      behavior: HitTestBehavior.opaque,
      onTapDown: widget.enabled ? (_) => setState(() => _pressed = true) : null,
      onTapUp: widget.enabled ? (_) => setState(() => _pressed = false) : null,
      onTapCancel: () => setState(() => _pressed = false),
      onTap: widget.enabled ? widget.onTap : null,
      child: AnimatedScale(
        scale: _pressed ? 0.88 : 1.0,
        duration: const Duration(milliseconds: 120),
        curve: Curves.easeOut,
        child: SizedBox(
          width: 72,
          height: 72,
          child: Center(
            child: Icon(
              widget.isPlaying ? Icons.pause_rounded : Icons.play_arrow_rounded,
              size: 48,
              color: widget.enabled
                  ? (_pressed
                        ? Colors.white.withValues(alpha: 0.72)
                        : AgileUiColors.text)
                  : AgileUiColors.textSub.withValues(alpha: 0.45),
            ),
          ),
        ),
      ),
    );
  }
}

/// Compact live audio signal path pill rendered directly beneath the progress bar (Agile #5).
class _AgileInlineAudioPipelineBar extends ConsumerWidget {
  const _AgileInlineAudioPipelineBar({required this.onOpenDetail});

  final VoidCallback onOpenDetail;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final track = ref.watch(playbackProvider.select((s) => s.track));
    final isPlaying = ref.watch(playbackProvider.select((s) => s.isPlaying));
    final route = ref.watch(audioOutputRouteProvider);
    final l10n = ref.watch(windChimeL10nProvider);

    final srHz = track?.sampleRateHz ?? 0;
    final String srText;
    if (srHz >= 1000000) {
      srText = '${(srHz / 1000000.0).toStringAsFixed(1)}MHz';
    } else if (srHz > 0) {
      final khz = srHz / 1000.0;
      srText = khz == khz.roundToDouble()
          ? '${khz.round()}kHz'
          : '${khz.toStringAsFixed(1)}kHz';
    } else {
      srText = '--kHz';
    }
    final bitDepth = track?.bitDepth ?? 0;
    final bitText = bitDepth > 0 ? '${bitDepth}bit' : '32bit';
    final rawDev = route.deviceName.trim().isNotEmpty
        ? route.deviceName.trim()
        : l10n.routeSpeaker;
    final devText = rawDev.length > 12 ? '${rawDev.substring(0, 12)}…' : rawDev;

    return GestureDetector(
      key: const ValueKey<String>('agile_player_pipeline_bar'),
      behavior: HitTestBehavior.opaque,
      onTap: onOpenDetail,
      onLongPress: onOpenDetail,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
        decoration: BoxDecoration(
          color: AgileUiColors.surface,
          borderRadius: BorderRadius.circular(999),
          border: Border.all(color: AgileUiColors.line, width: 0.8),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              '$srText $bitText',
              style: const TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w500,
                color: AgileUiColors.textSub,
                fontFeatures: [FontFeature.tabularFigures()],
              ),
            ),
            const SizedBox(width: 7),
            WindChimeRacingChevrons(
              color: AgileUiColors.textSub,
              animate: isPlaying,
              size: 11,
            ),
            const SizedBox(width: 7),
            Text(
              devText,
              style: const TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w500,
                color: AgileUiColors.textSub,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Exact `angle_ui` `.progress`: isolated 5Hz `3px` white hairline fill + `11×11` knob on scrub.
class _AgileHairlineProgressBar extends ConsumerStatefulWidget {
  const _AgileHairlineProgressBar();

  @override
  ConsumerState<_AgileHairlineProgressBar> createState() =>
      _AgileHairlineProgressBarState();
}

class _AgileHairlineProgressBarState
    extends ConsumerState<_AgileHairlineProgressBar> {
  bool _adjusting = false;
  double? _dragRatio;

  @override
  Widget build(BuildContext context) {
    final pos = ref.watch(playbackPositionProvider);
    final fallbackDur = ref.watch(playbackProvider.select((s) => s.durationMs));
    final dur = pos.durationMs > 0 ? pos.durationMs : fallbackDur;

    final liveRatio = dur > 0 ? (pos.positionMs / dur).clamp(0.0, 1.0) : 0.0;
    final ratio = (_adjusting && _dragRatio != null) ? _dragRatio! : liveRatio;
    final shownMs = (_adjusting && _dragRatio != null && dur > 0)
        ? (_dragRatio! * dur).round()
        : pos.positionMs;

    void updateFromDx(double dx, double width) {
      if (dur <= 0 || width <= 0) return;
      final next = (dx / width).clamp(0.0, 1.0);
      setState(() {
        _adjusting = true;
        _dragRatio = next;
      });
      ref
          .read(playbackPositionProvider.notifier)
          .setScrubbing(true, previewPositionMs: (next * dur).round());
    }

    void commit() {
      if (!_adjusting) return;
      final targetMs = (_dragRatio != null && dur > 0)
          ? (_dragRatio! * dur).round()
          : pos.positionMs;
      setState(() {
        _adjusting = false;
        _dragRatio = null;
      });
      ref.read(playbackPositionProvider.notifier).setScrubbing(false);
      unawaited(ref.read(engineControllerProvider).seekAndSync(targetMs));
    }

    return Row(
      children: [
        SizedBox(
          width: 38,
          child: Text(
            formatDurationMs(shownMs),
            style: const TextStyle(
              fontSize: 11,
              color: AgileUiColors.textSub,
              fontFeatures: [FontFeature.tabularFigures()],
            ),
          ),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: LayoutBuilder(
            builder: (context, constraints) {
              final barW = constraints.maxWidth;
              return GestureDetector(
                behavior: HitTestBehavior.opaque,
                onHorizontalDragStart: (d) =>
                    updateFromDx(d.localPosition.dx, barW),
                onHorizontalDragUpdate: (d) =>
                    updateFromDx(d.localPosition.dx, barW),
                onHorizontalDragEnd: (_) => commit(),
                onHorizontalDragCancel: commit,
                onTapDown: (d) => updateFromDx(d.localPosition.dx, barW),
                onTapUp: (_) => commit(),
                child: SizedBox(
                  height: 28,
                  child: Stack(
                    alignment: Alignment.centerLeft,
                    clipBehavior: Clip.none,
                    children: [
                      Container(
                        height: 3,
                        width: barW,
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(3),
                          color: Colors.white.withValues(alpha: 0.16),
                        ),
                      ),
                      Container(
                        height: 3,
                        width: barW * ratio,
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(3),
                          color: AgileUiColors.text,
                        ),
                      ),
                      Positioned(
                        left: (barW * ratio - 5.5).clamp(-5.5, barW - 5.5),
                        child: AnimatedOpacity(
                          opacity: _adjusting ? 1.0 : 0.0,
                          duration: const Duration(milliseconds: 140),
                          child: Container(
                            width: 11,
                            height: 11,
                            decoration: const BoxDecoration(
                              shape: BoxShape.circle,
                              color: AgileUiColors.text,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              );
            },
          ),
        ),
        const SizedBox(width: 8),
        SizedBox(
          width: 38,
          child: Text(
            formatDurationMs(dur),
            textAlign: TextAlign.right,
            style: const TextStyle(
              fontSize: 11,
              color: AgileUiColors.textSub,
              fontFeatures: [FontFeature.tabularFigures()],
            ),
          ),
        ),
      ],
    );
  }
}

class _AgileLyricsPane extends ConsumerStatefulWidget {
  const _AgileLyricsPane({super.key});

  @override
  ConsumerState<_AgileLyricsPane> createState() => _AgileLyricsPaneState();
}

class _AgileLyricsPaneState extends ConsumerState<_AgileLyricsPane> {
  final ScrollController _scrollController = ScrollController();
  int _lastActive = -1;

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final lyricsState = ref.watch(trackLyricsProvider);
    final posMs = ref.watch(
      playbackPositionProvider.select((s) => s.positionMs),
    );
    final fontSize = ref.watch(uiPrefsProvider.select((s) => s.lyricsFontSize));
    final l10n = ref.watch(windChimeL10nProvider);
    final accent = Theme.of(context).colorScheme.primary;

    final data = lyricsState.data;
    final lines = data?.lines ?? const <LyricLineDto>[];
    final isSynced = data?.isSynced ?? false;
    int activeIdx = -1;
    if (isSynced) {
      for (int i = 0; i < lines.length; i++) {
        final t = lines[i].timeMs?.toInt();
        if (t != null && t <= posMs + 150) {
          activeIdx = i;
        } else if (t != null && t > posMs + 150) {
          break;
        }
      }
    }

    if (activeIdx >= 0 &&
        activeIdx != _lastActive &&
        _scrollController.hasClients) {
      _lastActive = activeIdx;
      final approxExtent = fontSize * 2.1 + 14;
      final viewport = _scrollController.position.viewportDimension;
      final maxScroll = _scrollController.position.maxScrollExtent;
      unawaited(
        _scrollController.animateTo(
          (activeIdx * approxExtent - viewport * 0.36).clamp(0.0, maxScroll),
          duration: const Duration(milliseconds: 240),
          curve: Curves.easeOutCubic,
        ),
      );
    }

    if (!lyricsState.hasLyrics) {
      return GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => ref
            .read(shellNavigationProvider.notifier)
            .setPlayerLyricsVisible(false),
        child: Center(
          child: Text(
            l10n.lyricsEmptyPlaceholder,
            style: TextStyle(
              fontSize: fontSize.clamp(14.0, 22.0),
              color: AgileUiColors.textSub,
            ),
          ),
        ),
      );
    }

    return ListView.builder(
      controller: _scrollController,
      padding: const EdgeInsets.symmetric(vertical: 32),
      itemCount: lines.length,
      itemBuilder: (context, index) {
        final line = lines[index];
        final isActive = index == activeIdx;
        final ms = line.timeMs?.toInt();
        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: ms == null
              ? () => ref
                    .read(shellNavigationProvider.notifier)
                    .setPlayerLyricsVisible(false)
              : () {
                  WindChimeHaptics.tap();
                  unawaited(ref.read(engineControllerProvider).seekAndSync(ms));
                },
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 7, horizontal: 6),
            child: Column(
              children: [
                Text(
                  line.text,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: isActive ? fontSize + 1.5 : fontSize,
                    fontWeight: isActive ? FontWeight.w700 : FontWeight.w400,
                    color: isActive ? accent : AgileUiColors.textSub,
                  ),
                ),
                if (line.translation != null &&
                    line.translation!.trim().isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: Text(
                      line.translation!,
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: math.max(11.0, fontSize - 2.5),
                        color: isActive
                            ? AgileUiColors.text
                            : AgileUiColors.textSub.withValues(alpha: 0.72),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        );
      },
    );
  }
}

/// Exact `angle_ui` `#timer_sheet`: 4-preset grid + custom H/M steppers + accent pill switch.
class _AgileSleepTimerSheet extends ConsumerStatefulWidget {
  const _AgileSleepTimerSheet();

  @override
  ConsumerState<_AgileSleepTimerSheet> createState() =>
      _AgileSleepTimerSheetState();
}

class _AgileSleepTimerSheetState extends ConsumerState<_AgileSleepTimerSheet> {
  static const List<int> _presets = [15, 30, 60, 90];
  int _hours = 0;
  int _minutes = 30;
  bool _waitEnd = false;

  @override
  void initState() {
    super.initState();
    final timer = ref.read(sleepTimerProvider);
    final prefs = ref.read(uiPrefsProvider);
    if (timer.active && timer.remainingSec > 0) {
      _hours = timer.remainingSec ~/ 3600;
      _minutes = (timer.remainingSec % 3600) ~/ 60;
    }
    _waitEnd = prefs.sleepStopAfterCurrent;
  }

  @override
  Widget build(BuildContext context) {
    final l10n = ref.watch(windChimeL10nProvider);
    final accent = Theme.of(context).colorScheme.primary;
    final totalMin = _hours * 60 + _minutes;

    Widget stepper(
      int value,
      String unit,
      VoidCallback onMinus,
      VoidCallback onPlus,
    ) {
      return Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          _circleStep('−', onMinus),
          const SizedBox(width: 8),
          SizedBox(
            width: 30,
            child: Text(
              '$value',
              textAlign: TextAlign.center,
              style: const TextStyle(
                fontSize: 20,
                fontWeight: FontWeight.w600,
                color: AgileUiColors.text,
                fontFeatures: [FontFeature.tabularFigures()],
              ),
            ),
          ),
          const SizedBox(width: 8),
          _circleStep('+', onPlus),
          const SizedBox(width: 6),
          Text(
            unit,
            style: const TextStyle(fontSize: 12, color: AgileUiColors.textSub),
          ),
        ],
      );
    }

    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 12, 20, 18),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    l10n.sleepTimer,
                    style: const TextStyle(
                      fontSize: 17,
                      fontWeight: FontWeight.w600,
                      color: AgileUiColors.text,
                    ),
                  ),
                ),
                AgileIconButton(
                  size: 36,
                  iconSize: 20,
                  icon: Icons.close_rounded,
                  onTap: () => Navigator.of(context).pop(),
                ),
              ],
            ),
            const SizedBox(height: 10),
            Row(
              children: [
                for (int i = 0; i < _presets.length; i++) ...[
                  if (i > 0) const SizedBox(width: 8),
                  Expanded(
                    child: GestureDetector(
                      onTap: () {
                        WindChimeHaptics.tap();
                        setState(() {
                          _hours = _presets[i] ~/ 60;
                          _minutes = _presets[i] % 60;
                        });
                      },
                      child: Container(
                        height: 40,
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(10),
                          color: totalMin == _presets[i]
                              ? AgileUiColors.text
                              : AgileUiColors.surface,
                        ),
                        alignment: Alignment.center,
                        child: Text(
                          '${_presets[i]} ${l10n.isEn ? "m" : "分钟"}',
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: totalMin == _presets[i]
                                ? FontWeight.w600
                                : FontWeight.w500,
                            color: totalMin == _presets[i]
                                ? const Color(0xFF000000)
                                : AgileUiColors.textSub,
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ],
            ),
            const SizedBox(height: 18),
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                stepper(
                  _hours,
                  l10n.isEn ? 'h' : '时',
                  () => setState(() => _hours = (_hours + 23) % 24),
                  () => setState(() => _hours = (_hours + 1) % 24),
                ),
                const SizedBox(width: 24),
                stepper(
                  _minutes,
                  l10n.isEn ? 'm' : '分',
                  () => setState(() => _minutes = (_minutes + 59) % 60),
                  () => setState(() => _minutes = (_minutes + 1) % 60),
                ),
              ],
            ),
            const SizedBox(height: 16),
            GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () {
                WindChimeHaptics.tap();
                setState(() => _waitEnd = !_waitEnd);
              },
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        l10n.stopAfterCurrentTrack,
                        style: const TextStyle(
                          fontSize: 14,
                          color: AgileUiColors.text,
                        ),
                      ),
                    ),
                    AnimatedContainer(
                      duration: const Duration(milliseconds: 180),
                      width: 46,
                      height: 27,
                      padding: const EdgeInsets.all(3),
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(999),
                        color: _waitEnd
                            ? accent
                            : Colors.white.withValues(alpha: 0.18),
                      ),
                      child: AnimatedAlign(
                        duration: const Duration(milliseconds: 180),
                        alignment: _waitEnd
                            ? Alignment.centerRight
                            : Alignment.centerLeft,
                        child: Container(
                          width: 21,
                          height: 21,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: _waitEnd
                                ? const Color(0xFF000000)
                                : AgileUiColors.text,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 10),
            _sheetBtn(
              label: l10n.startTimer,
              primary: true,
              onTap: () {
                if (totalMin <= 0) {
                  ref
                      .read(toastProvider.notifier)
                      .show(l10n.selectPositiveDuration);
                  return;
                }
                WindChimeHaptics.tap();
                unawaited(
                  ref
                      .read(uiPrefsProvider.notifier)
                      .setSleepStopAfterCurrent(_waitEnd),
                );
                unawaited(
                  rust_pb.setSleepTimer(
                    durationSec: totalMin * 60,
                    stopAfterCurrent: _waitEnd,
                  ),
                );
                Navigator.of(context).pop();
              },
            ),
            const SizedBox(height: 10),
            _sheetBtn(
              label: l10n.cancelTimer,
              primary: false,
              onTap: () {
                WindChimeHaptics.tap();
                unawaited(rust_pb.cancelSleepTimer());
                Navigator.of(context).pop();
              },
            ),
          ],
        ),
      ),
    );
  }

  Widget _circleStep(String symbol, VoidCallback onTap) {
    return GestureDetector(
      onTap: () {
        WindChimeHaptics.tick();
        onTap();
      },
      child: Container(
        width: 36,
        height: 36,
        decoration: const BoxDecoration(
          shape: BoxShape.circle,
          color: AgileUiColors.surface,
        ),
        alignment: Alignment.center,
        child: Text(
          symbol,
          style: const TextStyle(
            fontSize: 18,
            fontWeight: FontWeight.w500,
            color: AgileUiColors.text,
          ),
        ),
      ),
    );
  }

  Widget _sheetBtn({
    required String label,
    required bool primary,
    required VoidCallback onTap,
  }) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        height: 48,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(14),
          color: primary ? AgileUiColors.text : AgileUiColors.surface,
        ),
        alignment: Alignment.center,
        child: Text(
          label,
          style: TextStyle(
            fontSize: 15,
            fontWeight: FontWeight.w600,
            color: primary ? const Color(0xFF000000) : AgileUiColors.text,
          ),
        ),
      ),
    );
  }
}

class _AgileAudioPipelineSheet extends ConsumerWidget {
  const _AgileAudioPipelineSheet();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final track = ref.watch(playbackProvider.select((s) => s.track));
    final diag = ref.watch(
      engineBootstrapProvider.select((s) => s.diagnostics),
    );
    final route = ref.watch(audioOutputRouteProvider);
    final l10n = ref.watch(windChimeL10nProvider);

    final srHz = track?.sampleRateHz ?? 0;
    final srLabel = srHz > 0
        ? '${(srHz / 1000.0).toStringAsFixed(srHz % 1000 == 0 ? 0 : 1)}kHz'
        : '--';
    final audioInfo = track != null
        ? '${(track.codec.isNotEmpty ? track.codec : track.format.name).toUpperCase()} · $srLabel · ${track.bitDepth}bit · ${track.channels}ch'
        : l10n.unknownTrack;
    final resampling = diag?.resamplingActive ?? false;
    final trackInfo =
        '32bit DSP · ${resampling ? l10n.pipelineResampleActive : l10n.pipelineResampleBypass}';
    final backend = switch (diag?.activeBackend) {
      AudioBackendKindDto.openSlEs => 'OpenSL ES',
      AudioBackendKindDto.audioTrack => 'AudioTrack',
      AudioBackendKindDto.cpalDesktop => 'Desktop',
      _ => 'AAudio',
    };
    final outSr = diag?.actualOutputSampleRateHz ?? 0;
    final outSrText = outSr > 0
        ? '${(outSr / 1000.0).toStringAsFixed(outSr % 1000 == 0 ? 0 : 1)} kHz'
        : '--';
    final outputInfo =
        '$backend · $outSrText · XRuns: ${diag?.xrunCount ?? BigInt.zero}';
    final routeKind = switch (route.kind) {
      AudioOutputRouteKind.wired => l10n.routeWired,
      AudioOutputRouteKind.bluetooth =>
        route.bluetoothCodec.isNotEmpty
            ? '${l10n.routeBluetooth} (${route.bluetoothCodec})'
            : l10n.routeBluetooth,
      AudioOutputRouteKind.usbSystem ||
      AudioOutputRouteKind.usbExclusiveReserved => l10n.routeUsbSystem,
      AudioOutputRouteKind.speaker => l10n.routeSpeaker,
    };
    final hwInfo = '$routeKind · ${route.deviceName}';

    Widget row(String k, String v) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(
              width: 78,
              child: Text(
                k,
                style: const TextStyle(
                  fontSize: 13,
                  color: AgileUiColors.textSub,
                ),
              ),
            ),
            Expanded(
              child: Text(
                v,
                textAlign: TextAlign.right,
                style: const TextStyle(
                  fontSize: 13,
                  color: AgileUiColors.text,
                ),
              ),
            ),
          ],
        ),
      );
    }

    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 14, 20, 22),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    l10n.pipelineTitle,
                    style: const TextStyle(
                      fontSize: 17,
                      fontWeight: FontWeight.w600,
                      color: AgileUiColors.text,
                    ),
                  ),
                ),
                AgileIconButton(
                  size: 36,
                  iconSize: 20,
                  icon: Icons.close_rounded,
                  onTap: () => Navigator.of(context).pop(),
                ),
              ],
            ),
            const Divider(color: AgileUiColors.line),
            row(l10n.pipelineStageAudio, audioInfo),
            row(l10n.pipelineStageTrack, trackInfo),
            row(l10n.pipelineStageOutput, outputInfo),
            row(l10n.pipelineStageHardware, hwInfo),
          ],
        ),
      ),
    );
  }
}
