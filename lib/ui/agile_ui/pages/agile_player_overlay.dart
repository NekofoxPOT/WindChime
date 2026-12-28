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

/// Fullscreen Player Overlay blooming directly out of `.mini_disc`'s exact center
/// (`angle_ui/css/style.css` `.player_overlay`, `420ms cubic-bezier(0.22, 0.61, 0.36, 1)`):
///
/// - Top bar: left collapse chevron (`⌄`), right 3-dot button opening `#1C1C1E` floating menu.
/// - Hero `min(64vw, 33vh, 320px)` rounded-`26` cover (tap to toggle synced lyrics view).
/// - Centered `21px w600` title & `13px #8E8E93` artist.
/// - 5-control row with iconic `64×64` solid white circle Play/Pause button (`#FFFFFF` + `#000000`).
/// - Isolated 5Hz `3px` hairline scrub bar with white dot knob visible while dragging.
/// - Active sleep timer pill (`定时 mm:ss`) + `angle_ui` `#141414` Sleep Timer & Volume sheets.
class AgilePlayerOverlay extends ConsumerStatefulWidget {
  const AgilePlayerOverlay({
    super.key,
    required this.animation,
    required this.originCenter,
    required this.onClose,
    required this.onOpenQueue,
    required this.onOpenSettings,
  });

  final Animation<double> animation;
  final Offset? originCenter;
  final VoidCallback onClose;
  final VoidCallback onOpenQueue;
  final VoidCallback onOpenSettings;

  @override
  ConsumerState<AgilePlayerOverlay> createState() => _AgilePlayerOverlayState();
}

class _AgilePlayerOverlayState extends ConsumerState<AgilePlayerOverlay> {
  bool _menuOpen = false;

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
    setState(() => _menuOpen = false);
    WindChimeHaptics.tap();
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (_) => const _AgileSleepTimerSheet(),
    );
  }

  void _openVolumeSheet() {
    setState(() => _menuOpen = false);
    WindChimeHaptics.tap();
    showModalBottomSheet<void>(
      context: context,
      builder: (_) => const _AgileVolumeSheet(),
    );
  }

  void _openPipelineSheet() {
    setState(() => _menuOpen = false);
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

        // Exact transform-origin aligned to circular `.mini_disc` center!
        final origin =
            widget.originCenter ?? Offset(w - 41.0, h - bottomPad - 43.0);
        final alignX = ((origin.dx / math.max(1.0, w)) * 2.0 - 1.0).clamp(
          -1.0,
          1.0,
        );
        final alignY = ((origin.dy / math.max(1.0, h)) * 2.0 - 1.0).clamp(
          -1.0,
          1.0,
        );
        final originAlign = Alignment(alignX, alignY);

        final coverSize = math.min(math.min(w * 0.64, h * 0.33), 320.0);

        final Widget body = GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () {
            if (_menuOpen) setState(() => _menuOpen = false);
          },
          child: ColoredBox(
            color: AgileUiColors.bg,
            child: Stack(
              fit: StackFit.expand,
              children: [
                Column(
                  children: [
                    // `.player_header`
                    Padding(
                      padding: EdgeInsets.fromLTRB(16, topPad + 6, 16, 0),
                      child: SizedBox(
                        height: 50,
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            AgileIconButton(
                              key: const ValueKey<String>('agile_player_close'),
                              icon: Icons.keyboard_arrow_down_rounded,
                              iconSize: 28,
                              semanticLabel: l10n.back,
                              onTap: () {
                                WindChimeHaptics.tap();
                                setState(() => _menuOpen = false);
                                widget.onClose();
                              },
                            ),
                            AgileIconButton(
                              key: const ValueKey<String>('agile_player_more'),
                              icon: Icons.more_vert_rounded,
                              iconSize: 22,
                              onTap: () {
                                WindChimeHaptics.tap();
                                setState(() => _menuOpen = !_menuOpen);
                              },
                            ),
                          ],
                        ),
                      ),
                    ),

                    // `.player_main`
                    Expanded(
                      child: Padding(
                        padding: EdgeInsets.fromLTRB(
                          26,
                          0,
                          26,
                          bottomPad + 20,
                        ),
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            // Cover <-> Lyrics stage
                            AnimatedSwitcher(
                              duration: const Duration(milliseconds: 220),
                              switchInCurve: Curves.easeOut,
                              switchOutCurve: Curves.easeIn,
                              child: showLyrics
                                  ? SizedBox(
                                      key: const ValueKey<String>(
                                        'agile_lyrics_box',
                                      ),
                                      width: double.infinity,
                                      height: math.max(coverSize + 40, 260.0),
                                      child: const _AgileLyricsPane(),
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
                                      child: AgileCoverBox(
                                        coverPath: coverPath,
                                        size: coverSize,
                                        borderRadius: 26,
                                        cacheWidth: 720,
                                        placeholderIconSize: 56,
                                        shadows: const [
                                          BoxShadow(
                                            color: Color.fromRGBO(0, 0, 0, 0.65),
                                            offset: Offset(0, 24),
                                            blurRadius: 70,
                                          ),
                                        ],
                                      ),
                                    ),
                            ),

                            // `.song_info` (centered 21px title + 13px artist)
                            const SizedBox(height: 30),
                            Text(
                              title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              textAlign: TextAlign.center,
                              style: const TextStyle(
                                fontSize: 21,
                                fontWeight: FontWeight.w600,
                                height: 1.3,
                                color: AgileUiColors.text,
                              ),
                            ),
                            const SizedBox(height: 6),
                            Text(
                              artist,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              textAlign: TextAlign.center,
                              style: const TextStyle(
                                fontSize: 13,
                                color: AgileUiColors.textSub,
                              ),
                            ),

                            // `.controls` (`maxWidth: 380`, `marginTop: 36`)
                            const SizedBox(height: 36),
                            ConstrainedBox(
                              constraints: const BoxConstraints(maxWidth: 380),
                              child: Row(
                                mainAxisAlignment:
                                    MainAxisAlignment.spaceBetween,
                                children: [
                                  AgileIconButton(
                                    size: 46,
                                    iconSize: 24,
                                    icon: _playModeIcon(playMode),
                                    semanticLabel: l10n.playModeLabel(playMode),
                                    onTap: () =>
                                        unawaited(_cyclePlayMode(playMode, l10n)),
                                  ),
                                  AgileIconButton(
                                    size: 46,
                                    iconSize: 28,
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
                                  // Iconic `.main_button`: 64×64 solid white circle + black icon
                                  _AgileMainPlayButton(
                                    isPlaying: isPlaying,
                                    enabled: hasTrack,
                                    onTap: () {
                                      WindChimeHaptics.impact();
                                      unawaited(rust_pb.togglePlayPause());
                                    },
                                  ),
                                  AgileIconButton(
                                    size: 46,
                                    iconSize: 28,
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
                                    semanticLabel:
                                        isFavorite ? l10n.unlike : l10n.like,
                                    onTap: !hasTrack
                                        ? null
                                        : () {
                                            WindChimeHaptics.tap();
                                            unawaited(
                                              ref
                                                  .read(engineControllerProvider)
                                                  .toggleCurrentFavorite(),
                                            );
                                          },
                                  ),
                                ],
                              ),
                            ),

                            // `.progress` (`maxWidth: 380`, `marginTop: 28`)
                            const SizedBox(height: 28),
                            ConstrainedBox(
                              constraints: const BoxConstraints(maxWidth: 380),
                              child: const _AgileHairlineProgressBar(),
                            ),

                            // `.timer_badge`
                            if (timerState.active) ...[
                              const SizedBox(height: 10),
                              GestureDetector(
                                onTap: _openSleepTimerSheet,
                                child: Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 12,
                                    vertical: 5,
                                  ),
                                  decoration: BoxDecoration(
                                    color: AgileUiColors.surface,
                                    borderRadius: BorderRadius.circular(999),
                                  ),
                                  child: Text(
                                    (timerState.stopAfterCurrent &&
                                            timerState.remainingSec == 0)
                                        ? l10n.sleepWaitingTrackEnd
                                        : '${l10n.isEn ? "Timer" : "定时"} ${formatDurationMs(timerState.remainingSec * 1000)}',
                                    style: const TextStyle(
                                      fontSize: 11,
                                      color: AgileUiColors.textSub,
                                      fontFeatures: [
                                        FontFeature.tabularFigures(),
                                      ],
                                    ),
                                  ),
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                    ),
                  ],
                ),

                // Floating `.detail_menu` (`#1C1C1E`, top-right dropdown)
                if (_menuOpen)
                  Positioned(
                    top: topPad + 54,
                    right: 16,
                    child: _AgileDropdownMenu(
                      items: [
                        _AgileMenuEntry(
                          icon: Icons.queue_music_rounded,
                          label: l10n.playlistHeaderTitle,
                          onTap: () {
                            setState(() => _menuOpen = false);
                            widget.onOpenQueue();
                          },
                        ),
                        _AgileMenuEntry(
                          icon: Icons.lyrics_outlined,
                          label: showLyrics
                              ? (l10n.isEn ? 'Album Cover' : '专辑封面')
                              : (l10n.isEn ? 'Lyrics' : '歌词'),
                          onTap: () {
                            setState(() => _menuOpen = false);
                            ref
                                .read(shellNavigationProvider.notifier)
                                .setPlayerLyricsVisible(!showLyrics);
                          },
                        ),
                        _AgileMenuEntry(
                          icon: Icons.timer_outlined,
                          label: l10n.sleepTimer,
                          onTap: _openSleepTimerSheet,
                        ),
                        _AgileMenuEntry(
                          icon: Icons.volume_up_rounded,
                          label: l10n.isEn ? 'Volume' : '音量',
                          onTap: _openVolumeSheet,
                        ),
                        _AgileMenuEntry(
                          icon: Icons.graphic_eq_rounded,
                          label: l10n.pipelineTitle,
                          onTap: _openPipelineSheet,
                        ),
                        _AgileMenuEntry(
                          icon: Icons.settings_outlined,
                          label: l10n.settingsTitle,
                          onTap: () {
                            setState(() => _menuOpen = false);
                            widget.onOpenSettings();
                          },
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
        );

        return AnimatedBuilder(
          animation: widget.animation,
          child: body,
          builder: (context, child) {
            final rawT = widget.animation.value.clamp(0.0, 1.0);
            final curvedT = AgileUiMotion.playerOverlayCurve.transform(rawT);
            final scale = lerpDouble(0.10, 1.0, curvedT) ?? 1.0;
            final opacity = Curves.ease.transform(
              (rawT / 0.72).clamp(0.0, 1.0),
            );
            return Opacity(
              opacity: opacity,
              child: Transform.scale(
                alignment: originAlign,
                scale: scale,
                child: child,
              ),
            );
          },
        );
      },
    );
  }
}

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
      behavior: HitTestBehavior.opaque,
      onTapDown: widget.enabled ? (_) => setState(() => _pressed = true) : null,
      onTapUp: widget.enabled ? (_) => setState(() => _pressed = false) : null,
      onTapCancel: () => setState(() => _pressed = false),
      onTap: widget.enabled ? widget.onTap : null,
      child: AnimatedScale(
        scale: _pressed ? 0.94 : 1.0,
        duration: const Duration(milliseconds: 120),
        child: Container(
          width: 64,
          height: 64,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: _pressed ? const Color(0xFFE2E2E2) : AgileUiColors.text,
          ),
          alignment: Alignment.center,
          child: Icon(
            widget.isPlaying ? Icons.pause_rounded : Icons.play_arrow_rounded,
            size: 32,
            color: const Color(0xFF000000),
          ),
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
                      // 3px background track
                      Container(
                        height: 3,
                        width: barW,
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(3),
                          color: Colors.white.withValues(alpha: 0.16),
                        ),
                      ),
                      // 3px pure-white fill
                      Container(
                        height: 3,
                        width: barW * ratio,
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(3),
                          color: AgileUiColors.text,
                        ),
                      ),
                      // 11×11 knob fades in smoothly while scrubbing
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
  const _AgileLyricsPane();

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
    final posMs = ref.watch(playbackPositionProvider.select((s) => s.positionMs));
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

class _AgileMenuEntry {
  const _AgileMenuEntry({
    required this.icon,
    required this.label,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;
}

class _AgileDropdownMenu extends StatelessWidget {
  const _AgileDropdownMenu({required this.items});

  final List<_AgileMenuEntry> items;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 156,
      padding: const EdgeInsets.all(6),
      decoration: BoxDecoration(
        color: AgileUiColors.menuBg,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: AgileUiColors.line, width: 1.0),
        boxShadow: const [
          BoxShadow(
            color: Color.fromRGBO(0, 0, 0, 0.60),
            offset: Offset(0, 12),
            blurRadius: 40,
          ),
        ],
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final item in items)
            InkWell(
              borderRadius: BorderRadius.circular(10),
              onTap: item.onTap,
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 11,
                ),
                child: Row(
                  children: [
                    Icon(item.icon, size: 18, color: AgileUiColors.textSub),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        item.label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 14.5,
                          color: AgileUiColors.text,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
        ],
      ),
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

    Widget stepper(int value, String unit, VoidCallback onMinus, VoidCallback onPlus) {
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

class _AgileVolumeSheet extends ConsumerStatefulWidget {
  const _AgileVolumeSheet();

  @override
  ConsumerState<_AgileVolumeSheet> createState() => _AgileVolumeSheetState();
}

class _AgileVolumeSheetState extends ConsumerState<_AgileVolumeSheet> {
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
    final accent = Theme.of(context).colorScheme.primary;
    final minV = _vol.min.toDouble();
    final maxV = math.max(_vol.max, _vol.min + 1).toDouble();
    final curV = _vol.current.toDouble().clamp(minV, maxV);

    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 14, 20, 22),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Text(
                  l10n.isEn ? 'Volume' : '音量',
                  style: const TextStyle(
                    fontSize: 17,
                    fontWeight: FontWeight.w600,
                    color: AgileUiColors.text,
                  ),
                ),
                const Spacer(),
                Text(
                  '${_vol.current} / ${_vol.max}',
                  style: const TextStyle(
                    fontSize: 13,
                    color: AgileUiColors.textSub,
                    fontFeatures: [FontFeature.tabularFigures()],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            SliderTheme(
              data: SliderTheme.of(context).copyWith(
                activeTrackColor: accent,
                inactiveTrackColor: AgileUiColors.surfaceActive,
                thumbColor: AgileUiColors.text,
              ),
              child: Slider(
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
            ),
          ],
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
    final outputInfo = '$backend · $outSrText · XRuns: ${diag?.xrunCount ?? BigInt.zero}';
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
