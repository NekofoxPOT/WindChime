import 'dart:async';
import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter/scheduler.dart';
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
import 'package:windchime/ui/agile_ui/widgets/agile_mini_disc_capsule.dart';
import 'package:windchime/ui/fluid_ui/theme/windchime_motion.dart';
import 'package:windchime/ui/fluid_ui/widgets/racing_chevrons.dart';

/// Fullscreen Player Overlay for `agile_ui` (灵动) — Phase 4 Redesign:
///
/// - Unified single master curve (`AgileUiMotion.playerMasterOpenCurve` /
///   `playerMasterCloseCurve`) locking container bloom, cover flight, play icon
///   flight, chrome fade, and shell depth recede into 100% synchronized motion (`灵动 #4`).
/// - **Default Mode (`灵动 #5`)**:
///   - Circular spinning vinyl cover (`ClipOval`, ~24s/rev on isolated `Ticker` +
///     `ValueNotifier<double>`, pauses cleanly in place).
///   - Horizontal swipe on cover slides Prev/Next disc left/right.
///   - Pull DOWN on cover (or tap Lyrics icon / cover) runs a seamless 1-shot morph
///     into **Apple Music Big-Font Lyrics Mode**:
///     - Top-right buttons (Timer, Lyrics, Volume) shrink & glide upward leaving `⌄`.
///     - Controls fade/shrink while the circular cover & Play/Pause icon morph down
///       into a permanent Title-Expanded Mini-Disc Capsule in the bottom-left/right
///       corner honoring `discOnRight` (`不可标题隐藏`).
/// - **Apple Music Lyrics Mode**:
///   - Large bold left-aligned lyrics with distance/edge optical blur & top/bottom fade.
///   - Horizontal swipe on lyrics switches Prev/Next track with left/right slide.
///   - Bottom expanded capsule: vertical swipe skip, tap circle Play/Pause, long-press
///     title horizontal relative scrub, tap title/info area returns to Default Mode.
///   - Left & right `46px` edge zones: tap returns to Default Mode; long-press + vertical
///     drag pops in a sleek vertical translucent relative volume bar!
class AgilePlayerOverlay extends ConsumerStatefulWidget {
  const AgilePlayerOverlay({
    super.key,
    required this.animation,
    required this.sourceCoverRect,
    required this.discOnRight,
    required this.onClose,
    required this.onOpenQueue,
  });

  final Animation<double> animation;
  final Rect? sourceCoverRect;
  final bool discOnRight;
  final VoidCallback onClose;
  final VoidCallback onOpenQueue;

  @override
  ConsumerState<AgilePlayerOverlay> createState() => _AgilePlayerOverlayState();
}

enum _CoverDragAxis { none, horizontalSkip, pullDownLyrics }

class _AgilePlayerOverlayState extends ConsumerState<AgilePlayerOverlay>
    with TickerProviderStateMixin {
  static const double _vinylRadPerSec = (2.0 * math.pi) / 24.0;
  static const double _pullLyricsSpanPx = 160.0;

  late final Ticker _vinylTicker;
  final ValueNotifier<double> _vinylAngle = ValueNotifier<double>(0.0);
  Duration _lastVinylTick = Duration.zero;

  late final AnimationController _lyricsModeCtrl;

  // Cover 2-axis gesture state
  _CoverDragAxis _coverAxis = _CoverDragAxis.none;
  double _coverDragAccumX = 0.0;
  double _coverDragAccumY = 0.0;
  double _coverDragDx = 0.0;
  int _horizontalSlideDir = 1;

  // Lyrics Mode bottom capsule gesture state
  int _lyricsCapsuleSlideDir = 1;
  bool _lyricsTitleScrubActive = false;
  bool _lyricsCapsuleDragging = false;
  double _lyricsCapsuleDragY = 0.0;

  // Inline Volume & Lyrics side-edge relative volume bar state
  bool _volumeBarOpen = false;
  bool _edgeVolVisible = false;
  bool _edgeVolOnLeft = true;
  int _edgeVolBase = 0;
  int _lastEdgeHapticVol = -1;
  HardwareVolumeSnapshot _vol = const HardwareVolumeSnapshot(
    min: 0,
    current: 8,
    max: 15,
  );
  StreamSubscription<HardwareVolumeSnapshot>? _volSub;

  @override
  void initState() {
    super.initState();
    final initialLyrics = ref.read(shellNavigationProvider).playerLyricsVisible;
    _lyricsModeCtrl = AnimationController(
      vsync: this,
      duration: AgileUiMotion.playerOverlayDuration,
      reverseDuration: AgileUiMotion.playerOverlayReverse,
      value: initialLyrics ? 1.0 : 0.0,
    );

    _vinylTicker = createTicker(_onVinylTick);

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
    _vinylTicker.dispose();
    _vinylAngle.dispose();
    _lyricsModeCtrl.dispose();
    super.dispose();
  }

  void _onVinylTick(Duration elapsed) {
    final dt = _lastVinylTick == Duration.zero
        ? (1.0 / 60.0)
        : ((elapsed - _lastVinylTick).inMicroseconds / 1000000.0).clamp(
            0.001,
            0.05,
          );
    _lastVinylTick = elapsed;
    _vinylAngle.value =
        (_vinylAngle.value + _vinylRadPerSec * dt) % (2.0 * math.pi);
  }

  void _syncVinylTicker(bool shouldSpin) {
    if (shouldSpin && !_vinylTicker.isActive) {
      _lastVinylTick = Duration.zero;
      _vinylTicker.start();
    } else if (!shouldSpin && _vinylTicker.isActive) {
      _vinylTicker.stop();
      _lastVinylTick = Duration.zero;
    }
  }

  Future<void> _refreshVolume() async {
    final snap = await WindChimePlatformBridge.instance.getSystemVolume();
    if (mounted) setState(() => _vol = snap);
  }

  void _enterLyricsMode() {
    setState(() {
      _volumeBarOpen = false;
      _coverDragDx = 0.0;
    });
    if (!ref.read(shellNavigationProvider).playerLyricsVisible) {
      ref.read(shellNavigationProvider.notifier).setPlayerLyricsVisible(true);
    }
    unawaited(_lyricsModeCtrl.forward());
  }

  void _exitLyricsMode() {
    setState(() {
      _edgeVolVisible = false;
      _lyricsCapsuleDragY = 0.0;
    });
    if (ref.read(shellNavigationProvider).playerLyricsVisible) {
      ref.read(shellNavigationProvider.notifier).setPlayerLyricsVisible(false);
    }
    unawaited(_lyricsModeCtrl.reverse());
  }

  // -------------------------------------------------------------------------
  // Default Mode Circular Cover 2-Axis Gestures (Horizontal Skip | Pull Down Lyrics)
  // -------------------------------------------------------------------------

  void _onCoverPanStart(DragStartDetails _) {
    _coverAxis = _CoverDragAxis.none;
    _coverDragAccumX = 0.0;
    _coverDragAccumY = 0.0;
  }

  void _onCoverPanUpdate(DragUpdateDetails d) {
    _coverDragAccumX += d.delta.dx;
    _coverDragAccumY += d.delta.dy;

    if (_coverAxis == _CoverDragAxis.none) {
      final dist = math.sqrt(
        _coverDragAccumX * _coverDragAccumX +
            _coverDragAccumY * _coverDragAccumY,
      );
      if (dist < 10.0) return;
      if (_coverDragAccumX.abs() >= _coverDragAccumY.abs()) {
        _coverAxis = _CoverDragAxis.horizontalSkip;
      } else if (_coverDragAccumY > 0) {
        _coverAxis = _CoverDragAxis.pullDownLyrics;
        setState(() => _volumeBarOpen = false);
      } else {
        // Ignore upward swipe on cover so it never feels glitchy
        return;
      }
    }

    if (_coverAxis == _CoverDragAxis.horizontalSkip) {
      setState(() {
        _coverDragDx = _coverDragAccumX.clamp(-140.0, 140.0);
      });
      return;
    }

    if (_coverAxis == _CoverDragAxis.pullDownLyrics) {
      _lyricsModeCtrl.value = (_coverDragAccumY / _pullLyricsSpanPx).clamp(
        0.0,
        1.0,
      );
    }
  }

  void _onCoverPanEnd(DragEndDetails d) {
    final axis = _coverAxis;
    final dx = _coverDragAccumX;
    final vx = d.velocity.pixelsPerSecond.dx;
    final vy = d.velocity.pixelsPerSecond.dy;

    _coverAxis = _CoverDragAxis.none;
    _coverDragAccumX = 0.0;
    _coverDragAccumY = 0.0;

    if (axis == _CoverDragAxis.horizontalSkip) {
      if (dx <= -56.0 || (dx <= -28.0 && vx <= -360.0)) {
        WindChimeHaptics.impact();
        setState(() {
          _horizontalSlideDir = 1;
          _coverDragDx = 0.0;
        });
        ref.read(playbackProvider.notifier).hintTrackSwitchDirection(1);
        unawaited(rust_pb.nextTrack());
      } else if (dx >= 56.0 || (dx >= 28.0 && vx >= 360.0)) {
        WindChimeHaptics.impact();
        setState(() {
          _horizontalSlideDir = -1;
          _coverDragDx = 0.0;
        });
        ref.read(playbackProvider.notifier).hintTrackSwitchDirection(-1);
        unawaited(rust_pb.prevTrack());
      } else {
        setState(() => _coverDragDx = 0.0);
      }
      return;
    }

    if (axis == _CoverDragAxis.pullDownLyrics) {
      if (_lyricsModeCtrl.value >= 0.30 || vy >= 340.0) {
        WindChimeHaptics.tap();
        _enterLyricsMode();
      } else {
        unawaited(_lyricsModeCtrl.reverse());
      }
    }
  }

  void _onCoverPanCancel() {
    final axis = _coverAxis;
    _coverAxis = _CoverDragAxis.none;
    _coverDragAccumX = 0.0;
    _coverDragAccumY = 0.0;
    if (axis == _CoverDragAxis.horizontalSkip) {
      setState(() => _coverDragDx = 0.0);
    } else if (axis == _CoverDragAxis.pullDownLyrics) {
      if (_lyricsModeCtrl.value >= 0.5) {
        _enterLyricsMode();
      } else {
        unawaited(_lyricsModeCtrl.reverse());
      }
    }
  }

  // -------------------------------------------------------------------------
  // Lyrics Mode Side-Edge Relative Volume Gestures (`歌词模式 #3, #4`)
  // -------------------------------------------------------------------------

  void _startEdgeVolume(bool isLeft) {
    WindChimeHaptics.heavy();
    unawaited(_refreshVolume());
    setState(() {
      _edgeVolOnLeft = isLeft;
      _edgeVolBase = _vol.current;
      _lastEdgeHapticVol = _vol.current;
      _edgeVolVisible = true;
    });
  }

  void _updateEdgeVolume(LongPressMoveUpdateDetails details) {
    if (!_edgeVolVisible) return;
    final span = math.max(1, _vol.max - _vol.min);
    final deltaSteps = ((-details.offsetFromOrigin.dy) / 180.0 * span).round();
    final next = (_edgeVolBase + deltaSteps).clamp(_vol.min, _vol.max);
    if (next == _vol.current) return;

    final int hapticStride = span <= 25 ? 1 : 4;
    if ((next - _lastEdgeHapticVol).abs() >= hapticStride) {
      _lastEdgeHapticVol = next;
      WindChimeHaptics.tick();
    }

    setState(() {
      _vol = HardwareVolumeSnapshot(
        min: _vol.min,
        current: next,
        max: _vol.max,
        stepUnit: _vol.stepUnit,
      );
    });
    unawaited(WindChimePlatformBridge.instance.setSystemVolume(next));
  }

  void _endEdgeVolume() {
    if (_edgeVolVisible && mounted) {
      setState(() => _edgeVolVisible = false);
    }
  }

  // -------------------------------------------------------------------------
  // Misc Player Actions
  // -------------------------------------------------------------------------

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

  Widget _buildEdgeGestureZone({required bool isLeft}) {
    return GestureDetector(
      key: ValueKey<String>(
        isLeft ? 'agile_lyrics_left_edge' : 'agile_lyrics_right_edge',
      ),
      behavior: HitTestBehavior.opaque,
      onTap: () {
        WindChimeHaptics.tap();
        _exitLyricsMode();
      },
      onLongPressStart: (_) => _startEdgeVolume(isLeft),
      onLongPressMoveUpdate: _updateEdgeVolume,
      onLongPressEnd: (_) => _endEdgeVolume(),
      onLongPressCancel: _endEdgeVolume,
      child: const SizedBox.expand(),
    );
  }

  Widget _buildVerticalEdgeVolumeBar(Color accent) {
    final minV = _vol.min.toDouble();
    final maxV = math.max(_vol.max, _vol.min + 1).toDouble();
    final ratio = ((_vol.current.toDouble() - minV) / (maxV - minV)).clamp(
      0.0,
      1.0,
    );

    return IgnorePointer(
      child: AnimatedOpacity(
        opacity: _edgeVolVisible ? 1.0 : 0.0,
        duration: const Duration(milliseconds: 160),
        curve: Curves.easeOutCubic,
        child: AnimatedScale(
          scale: _edgeVolVisible ? 1.0 : 0.88,
          duration: const Duration(milliseconds: 180),
          curve: Curves.easeOutBack,
          child: Container(
            key: const ValueKey<String>('agile_edge_volume_bar'),
            width: 38,
            height: 196,
            padding: const EdgeInsets.symmetric(vertical: 12),
            decoration: BoxDecoration(
              color: Colors.black.withValues(alpha: 0.62),
              borderRadius: BorderRadius.circular(999),
              border: Border.all(
                color: Colors.white.withValues(alpha: 0.16),
                width: 1.0,
              ),
              boxShadow: const [
                BoxShadow(
                  color: Color.fromRGBO(0, 0, 0, 0.45),
                  blurRadius: 18,
                  offset: Offset(0, 6),
                ),
              ],
            ),
            child: Column(
              children: [
                Text(
                  '${_vol.current}',
                  style: const TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                    color: AgileUiColors.text,
                    fontFeatures: [FontFeature.tabularFigures()],
                  ),
                ),
                const SizedBox(height: 8),
                Expanded(
                  child: LayoutBuilder(
                    builder: (context, c) {
                      return Container(
                        width: 6,
                        decoration: BoxDecoration(
                          color: Colors.white.withValues(alpha: 0.18),
                          borderRadius: BorderRadius.circular(999),
                        ),
                        alignment: Alignment.bottomCenter,
                        child: Container(
                          width: 6,
                          height: c.maxHeight * ratio,
                          decoration: BoxDecoration(
                            color: accent,
                            borderRadius: BorderRadius.circular(999),
                          ),
                        ),
                      );
                    },
                  ),
                ),
                const SizedBox(height: 8),
                Icon(
                  _vol.current <= _vol.min
                      ? Icons.volume_off_rounded
                      : Icons.volume_up_rounded,
                  size: 16,
                  color: AgileUiColors.text,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildCircularSpinningVinyl({
    required String? coverPath,
    required double size,
    required double darkenOverlay,
    required List<BoxShadow>? shadows,
  }) {
    return RepaintBoundary(
      child: ValueListenableBuilder<double>(
        valueListenable: _vinylAngle,
        builder: (context, angle, child) {
          return Transform.rotate(angle: angle, child: child);
        },
        child: ClipOval(
          child: AgileCoverBox(
            coverPath: coverPath,
            size: size,
            borderRadius: size * 0.5,
            cacheWidth: 720,
            placeholderIconSize: (size * 0.22).clamp(18.0, 56.0),
            darkenOverlay: darkenOverlay,
            shadows: shadows,
          ),
        ),
      ),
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
    final dominantColors = ref.watch(
      playbackProvider.select((s) => s.dominantColors),
    );
    final pauseAmbientOnStop = ref.watch(
      uiPrefsProvider.select((s) => s.agilePauseAmbientOnStop),
    );
    final timerState = ref.watch(sleepTimerProvider);
    final l10n = ref.watch(windChimeL10nProvider);
    final accent = Theme.of(context).colorScheme.primary;
    final disableAnim = MediaQuery.disableAnimationsOf(context);

    // React cleanly to external lyrics visibility updates (e.g. Back button in shell).
    ref.listen<bool>(
      shellNavigationProvider.select((s) => s.playerLyricsVisible),
      (prev, next) {
        if (next && _lyricsModeCtrl.status != AnimationStatus.forward && _lyricsModeCtrl.value < 1.0) {
          setState(() => _volumeBarOpen = false);
          unawaited(_lyricsModeCtrl.forward());
        } else if (!next && _lyricsModeCtrl.status != AnimationStatus.reverse && _lyricsModeCtrl.value > 0.0) {
          setState(() => _edgeVolVisible = false);
          unawaited(_lyricsModeCtrl.reverse());
        }
      },
    );

    final trackId = track?.id ?? 0;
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

        // Shared coordinates across Default Mode, open/close flight, & Lyrics morph
        const double headerH = 48.0;
        final double headerTop = topPad + 6.0;
        final double headerBottom = headerTop + headerH;

        const double pipelineH = 34.0;
        const double progressH = 32.0;
        const double transportH = 72.0;
        const double titleBlockH = 56.0;
        final double bottomSafe = bottomPad + 22.0;

        final double pipelineTop = h - bottomSafe - pipelineH;
        final double progressTop = pipelineTop - 14.0 - progressH;
        final double transportTop = progressTop - 22.0 - transportH;
        final double titleTop = transportTop - 22.0 - titleBlockH;

        final double stageTop = headerBottom + 8.0;
        final double stageAvailH = math.max(160.0, titleTop - 18.0 - stageTop);
        final double coverSize = math
            .min(w - 52.0, math.min(w * 0.78, stageAvailH * 0.90))
            .clamp(160.0, 344.0);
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
              center: Offset(
                widget.discOnRight ? w - 41.0 : 41.0,
                h - bottomPad - 43.0,
              ),
              width: 50.0,
              height: 50.0,
            );
        final Offset sourcePlayCenter = sourceCoverRect.center;

        // Bottom permanent Title-Expanded Mini-Disc Capsule coordinates for Lyrics Mode
        const double capH = 58.0;
        final double capW =
            (capH + ((w - 24.0) * 0.48 - capH) * 0.62).clamp(158.0, 212.0);
        final double capTop = h - bottomPad - 16.0 - capH;
        final double capLeft = widget.discOnRight ? (w - 16.0 - capW) : 16.0;
        // Right mode (`[ Title | ● ]`): 50×50 cover sits on the RIGHT end (capLeft + capW - 54.0)
        // Left mode  (`[ ● | Title ]`): 50×50 cover sits on the LEFT end (capLeft + 4.0)
        final double miniCircleLeft = widget.discOnRight
            ? (capLeft + capW - 54.0)
            : (capLeft + 4.0);
        final Rect lyricsMiniCoverRect = Rect.fromLTWH(
          miniCircleLeft,
          capTop + 4.0,
          50.0,
          50.0,
        );

        return AnimatedBuilder(
          animation: Listenable.merge([widget.animation, _lyricsModeCtrl]),
          builder: (context, _) {
            final rawT = widget.animation.value.clamp(0.0, 1.0);
            final bool reversing =
                widget.animation.status == AnimationStatus.reverse;
            final bool settled = rawT >= 0.999;

            // Keep spinning vinyl ticker active ONLY when playing & visible in Default Mode
            final double rawL = _lyricsModeCtrl.value.clamp(0.0, 1.0);
            final bool shouldSpinVinyl =
                isPlaying && rawT > 0.01 && rawL < 0.99 && !disableAnim;
            _syncVinylTicker(shouldSpinVinyl);

            // Unified SINGLE master curve for open/close choreography (`灵动 #4`)
            final double masterT = reversing
                ? (1.0 -
                      AgileUiMotion.playerMasterCloseCurve.transform(
                        1.0 - rawT,
                      ))
                : AgileUiMotion.playerMasterOpenCurve.transform(rawT);
            final double clampedT = masterT.clamp(0.0, 1.0);

            // Unified SINGLE master curve for Default <-> Lyrics 1-shot morph (`灵动 #5`)
            final bool lyricsReversing =
                _lyricsModeCtrl.status == AnimationStatus.reverse;
            final double morphL = lyricsReversing
                ? (1.0 -
                      AgileUiMotion.playerMasterCloseCurve.transform(
                        1.0 - rawL,
                      ))
                : AgileUiMotion.playerMasterOpenCurve.transform(rawL);
            final double clampedL = morphL.clamp(0.0, 1.0);

            // Bloom container starts at exact outer dock circle diameter (58×58) so zero
            // empty progress-ring rim leaks around the blooming overlay on frames 1-5.
            final Rect fullRect = Rect.fromLTWH(0, 0, w, h);
            final Rect sourceOuterRect = sourceCoverRect.inflate(4.0);
            final Rect curRect = settled
                ? fullRect
                : (Rect.lerp(sourceOuterRect, fullRect, clampedT) ?? fullRect);
            final double maxR = math.max(
              0.0,
              math.min(curRect.width, curRect.height) * 0.5,
            );
            final double curRadius = settled
                ? 0.0
                : (lerpDouble(sourceOuterRect.width * 0.5, 0.0, clampedT) ??
                          0.0)
                      .clamp(0.0, maxR);

            // Open/Close Hero cover & Play icon (locked to masterT, circular throughout!)
            final Rect openHeroEndRect = rawL >= 0.99
                ? lyricsMiniCoverRect
                : targetCoverRect;
            final Offset openHeroEndPlay = rawL >= 0.99
                ? lyricsMiniCoverRect.center
                : targetPlayCenter;
            final double openHeroEndPlaySize = rawL >= 0.99 ? 22.0 : 48.0;

            final Rect rawOpenHeroRect =
                Rect.lerp(sourceCoverRect, openHeroEndRect, masterT) ??
                openHeroEndRect;
            final double openHeroW = rawOpenHeroRect.width.clamp(
              22.0,
              w * 1.04,
            );
            final Rect openHeroRect = Rect.fromCenter(
              center: rawOpenHeroRect.center,
              width: openHeroW,
              height: openHeroW,
            );
            final Offset openHeroPlayPos =
                Offset.lerp(sourcePlayCenter, openHeroEndPlay, masterT) ??
                openHeroEndPlay;
            final double openHeroPlaySize =
                (lerpDouble(22.0, openHeroEndPlaySize, masterT) ??
                        openHeroEndPlaySize)
                    .clamp(14.0, 60.0);
            final double openHeroDarken = rawL >= 0.99
                ? 0.28
                : (lerpDouble(0.28, 0.0, (clampedT * 1.45).clamp(0.0, 1.0)) ??
                          0.0)
                      .clamp(0.0, 1.0);

            // Default <-> Lyrics Morph Hero cover & Play icon (when settled && 0 < rawL < 1)
            final bool showLyricsMorphHero =
                settled && rawL > 0.001 && rawL < 0.999;
            final Rect rawMorphRect =
                Rect.lerp(targetCoverRect, lyricsMiniCoverRect, morphL) ??
                targetCoverRect;
            final double morphW = rawMorphRect.width.clamp(22.0, w * 1.04);
            final Rect morphCoverRect = Rect.fromCenter(
              center: rawMorphRect.center,
              width: morphW,
              height: morphW,
            );
            final Offset morphPlayPos =
                Offset.lerp(
                  targetPlayCenter,
                  lyricsMiniCoverRect.center,
                  morphL,
                ) ??
                targetPlayCenter;
            final double morphPlaySize =
                (lerpDouble(48.0, 22.0, clampedL) ?? 48.0).clamp(16.0, 56.0);
            final double morphDarken = (0.28 * clampedL).clamp(0.0, 0.28);

            // Coordinated opacities & transforms (chrome clears faster on close)
            final double chromeOpacity = reversing
                ? ((clampedT - 0.36) / 0.64).clamp(0.0, 1.0)
                : ((clampedT - 0.18) / 0.82).clamp(0.0, 1.0);
            final double topRightOpacity = (1.0 - clampedL * 1.45).clamp(
              0.0,
              1.0,
            );
            final double controlsOpacity = (1.0 - clampedL * 1.55).clamp(
              0.0,
              1.0,
            );
            final double lyricsOpacity = ((clampedL - 0.16) / 0.84).clamp(
              0.0,
              1.0,
            );
            final double capsuleOpacity = ((clampedL - 0.25) / 0.75).clamp(
              0.0,
              1.0,
            );

            final Widget innerFullScreenStage = Stack(
              fit: StackFit.expand,
              children: [
                // 1. Dark animated 3-color glowing backdrop
                Positioned.fill(
                  child: _AgileAmbientGlowBackdrop(
                    dominantColors: dominantColors,
                    accentColor: accent,
                    active: rawT > 0.001,
                    flowing: isPlaying || !pauseAmbientOnStop,
                  ),
                ),

                // 2. Surrounding Player Chrome
                Positioned.fill(
                  child: Opacity(
                    opacity: chromeOpacity,
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        // Top Bar: Collapse stays fixed; right actions shrink upward into Lyrics Mode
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
                                  setState(() {
                                    _volumeBarOpen = false;
                                    _edgeVolVisible = false;
                                  });
                                  widget.onClose();
                                },
                              ),
                              const Spacer(),
                              IgnorePointer(
                                ignoring: rawL > 0.05,
                                child: Opacity(
                                  opacity: topRightOpacity,
                                  child: Transform.translate(
                                    offset: Offset(0, -36.0 * clampedL),
                                    child: Transform.scale(
                                      scale: 1.0 - 0.35 * clampedL,
                                      alignment: Alignment.topRight,
                                      child: Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          GestureDetector(
                                            key: const ValueKey<String>(
                                              'agile_player_timer_btn',
                                            ),
                                            behavior: HitTestBehavior.opaque,
                                            onTap: _openSleepTimerSheet,
                                            child: AnimatedContainer(
                                              duration: const Duration(
                                                milliseconds: 180,
                                              ),
                                              height: 36,
                                              padding: EdgeInsets.symmetric(
                                                horizontal: timerState.active
                                                    ? 10
                                                    : 8,
                                              ),
                                              decoration: BoxDecoration(
                                                borderRadius:
                                                    BorderRadius.circular(999),
                                                color: timerState.active
                                                    ? accent.withValues(
                                                        alpha: 0.16,
                                                      )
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
                                                      (timerState
                                                                  .stopAfterCurrent &&
                                                              timerState
                                                                      .remainingSec ==
                                                                  0)
                                                          ? (l10n.isEn
                                                                ? 'End'
                                                                : '末曲')
                                                          : formatDurationMs(
                                                              timerState
                                                                      .remainingSec *
                                                                  1000,
                                                            ),
                                                      style: TextStyle(
                                                        fontSize: 11.5,
                                                        fontWeight:
                                                            FontWeight.w600,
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
                                          AgileIconButton(
                                            key: const ValueKey<String>(
                                              'agile_player_lyrics_btn',
                                            ),
                                            size: 40,
                                            iconSize: 21,
                                            icon: Icons.lyrics_outlined,
                                            color: AgileUiColors.textSub,
                                            semanticLabel: l10n.isEn
                                                ? 'Lyrics'
                                                : '歌词',
                                            onTap: () {
                                              WindChimeHaptics.tap();
                                              _enterLyricsMode();
                                            },
                                          ),
                                          const SizedBox(width: 2),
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
                                            semanticLabel: l10n.isEn
                                                ? 'Volume'
                                                : '音量',
                                            onTap: () {
                                              WindChimeHaptics.tap();
                                              unawaited(_refreshVolume());
                                              setState(
                                                () => _volumeBarOpen =
                                                    !_volumeBarOpen,
                                              );
                                            },
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),

                        // Settled Default Mode Circular Spinning Vinyl Cover Stage.
                        // Keep GestureDetector mounted throughout pull-down drag (`rawL < 0.999`
                        // or active pull) so dragging never cancels mid-flight!
                        if (settled &&
                            (rawL < 0.999 ||
                                _coverAxis == _CoverDragAxis.pullDownLyrics))
                          Positioned.fromRect(
                            rect: targetCoverRect,
                            child: GestureDetector(
                              key: const ValueKey<String>('agile_cover_box'),
                              behavior: HitTestBehavior.opaque,
                              onTap: () {
                                WindChimeHaptics.tap();
                                _enterLyricsMode();
                              },
                              onPanStart: _onCoverPanStart,
                              onPanUpdate: _onCoverPanUpdate,
                              onPanEnd: _onCoverPanEnd,
                              onPanCancel: _onCoverPanCancel,
                              child: Opacity(
                                opacity: rawL <= 0.001 ? 1.0 : 0.0,
                                child: AnimatedContainer(
                                  duration:
                                      _coverAxis ==
                                          _CoverDragAxis.horizontalSkip
                                      ? Duration.zero
                                      : const Duration(milliseconds: 220),
                                  curve: Curves.easeOutCubic,
                                  transform: Matrix4.translationValues(
                                    _coverDragDx,
                                    0.0,
                                    0.0,
                                  ),
                                  child: AnimatedScale(
                                    scale:
                                        _coverAxis ==
                                            _CoverDragAxis.horizontalSkip
                                        ? (1.0 -
                                              0.05 *
                                                  (_coverDragDx.abs() / 140.0)
                                                      .clamp(0.0, 1.0))
                                        : 1.0,
                                    duration:
                                        _coverAxis ==
                                            _CoverDragAxis.horizontalSkip
                                        ? Duration.zero
                                        : const Duration(milliseconds: 220),
                                    child: _AgileHorizontalCoverReel(
                                      trackId: trackId,
                                      direction: _horizontalSlideDir,
                                      child: Container(
                                        key: ValueKey<String>(
                                          'agile_vinyl_$trackId',
                                        ),
                                        decoration: const BoxDecoration(
                                          shape: BoxShape.circle,
                                          boxShadow: [
                                            BoxShadow(
                                              color: Color.fromRGBO(
                                                0,
                                                0,
                                                0,
                                                0.62,
                                              ),
                                              offset: Offset(0, 22),
                                              blurRadius: 62,
                                            ),
                                          ],
                                        ),
                                        child: _buildCircularSpinningVinyl(
                                          coverPath: coverPath,
                                          size: targetCoverRect.width,
                                          darkenOverlay: 0.0,
                                          shadows: null,
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),

                        // Inline Volume Slider capsule (Default Mode only)
                        if (rawL < 0.05)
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
                                                      AgileUiColors
                                                          .surfaceActive,
                                                  thumbColor:
                                                      AgileUiColors.text,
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
                                                if (next == _vol.current) {
                                                  return;
                                                }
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
                                                  WindChimePlatformBridge
                                                      .instance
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

                        // Default Mode Lower Stack (Title, Transport, Progress, Pipeline)
                        Positioned.fill(
                          child: IgnorePointer(
                            ignoring: rawL > 0.05,
                            child: Opacity(
                              opacity: controlsOpacity,
                              child: Transform.translate(
                                offset: Offset(0, 26.0 * clampedL),
                                child: Transform.scale(
                                  scale: 1.0 - 0.14 * clampedL,
                                  alignment: widget.discOnRight
                                      ? Alignment.bottomRight
                                      : Alignment.bottomLeft,
                                  child: Stack(
                                    fit: StackFit.expand,
                                    children: [
                                      // Title & Artist
                                      Positioned(
                                        left: 28,
                                        right: 28,
                                        top: titleTop,
                                        height: titleBlockH,
                                        child: Column(
                                          mainAxisAlignment:
                                              MainAxisAlignment.center,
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

                                      // 5-Control Transport Row
                                      Positioned(
                                        left: 22,
                                        right: 22,
                                        top: transportTop,
                                        height: transportH,
                                        child: Center(
                                          child: ConstrainedBox(
                                            constraints: const BoxConstraints(
                                              maxWidth: 388,
                                            ),
                                            child: Row(
                                              mainAxisAlignment:
                                                  MainAxisAlignment
                                                      .spaceBetween,
                                              children: [
                                                AgileIconButton(
                                                  size: 46,
                                                  iconSize: 24,
                                                  icon: _playModeIcon(playMode),
                                                  semanticLabel: l10n
                                                      .playModeLabel(playMode),
                                                  onTap: () => unawaited(
                                                    _cyclePlayMode(
                                                      playMode,
                                                      l10n,
                                                    ),
                                                  ),
                                                ),
                                                AgileIconButton(
                                                  size: 48,
                                                  iconSize: 32,
                                                  icon: Icons
                                                      .skip_previous_rounded,
                                                  semanticLabel: l10n.prevTrack,
                                                  onTap: !hasTrack
                                                      ? null
                                                      : () {
                                                          WindChimeHaptics
                                                              .impact();
                                                          setState(
                                                            () =>
                                                                _horizontalSlideDir =
                                                                    -1,
                                                          );
                                                          ref
                                                              .read(
                                                                playbackProvider
                                                                    .notifier,
                                                              )
                                                              .hintTrackSwitchDirection(
                                                                -1,
                                                              );
                                                          unawaited(
                                                            rust_pb.prevTrack(),
                                                          );
                                                        },
                                                ),
                                                Opacity(
                                                  opacity:
                                                      (settled &&
                                                          rawL <= 0.001)
                                                      ? 1.0
                                                      : 0.0,
                                                  child: _AgileMainPlayButton(
                                                    isPlaying: isPlaying,
                                                    enabled: hasTrack,
                                                    onTap: () {
                                                      WindChimeHaptics.impact();
                                                      unawaited(
                                                        rust_pb
                                                            .togglePlayPause(),
                                                      );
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
                                                          WindChimeHaptics
                                                              .impact();
                                                          setState(
                                                            () =>
                                                                _horizontalSlideDir =
                                                                    1,
                                                          );
                                                          ref
                                                              .read(
                                                                playbackProvider
                                                                    .notifier,
                                                              )
                                                              .hintTrackSwitchDirection(
                                                                1,
                                                              );
                                                          unawaited(
                                                            rust_pb.nextTrack(),
                                                          );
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
                                                          WindChimeHaptics
                                                              .tap();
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

                                      // Hairline Progress Bar
                                      Positioned(
                                        left: 24,
                                        right: 24,
                                        top: progressTop,
                                        height: progressH,
                                        child: Center(
                                          child: ConstrainedBox(
                                            constraints: const BoxConstraints(
                                              maxWidth: 388,
                                            ),
                                            child:
                                                const _AgileHairlineProgressBar(),
                                          ),
                                        ),
                                      ),

                                      // Audio Signal Path
                                      Positioned(
                                        left: 24,
                                        right: 24,
                                        top: pipelineTop,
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
                            ),
                          ),
                        ),

                        // Apple Music Big-Font Lyrics Stage + Side-Edge Return & Volume Bars
                        if (settled && rawL > 0.01)
                          Positioned(
                            left: 0,
                            right: 0,
                            top: headerBottom + 4.0,
                            bottom: h - capTop + 10.0,
                            child: IgnorePointer(
                              ignoring: rawL < 0.72,
                              child: Opacity(
                                opacity: lyricsOpacity,
                                child: Transform.translate(
                                  offset: Offset(0, -44.0 * (1.0 - clampedL)),
                                  child: Stack(
                                    fit: StackFit.expand,
                                    children: [
                                      _AgileAppleMusicLyricsPane(
                                        key: const ValueKey<String>(
                                          'agile_apple_lyrics_pane',
                                        ),
                                        onExitToDefault: _exitLyricsMode,
                                        onSwitchTrack: (dir) {
                                          setState(() {
                                            _horizontalSlideDir = dir;
                                            _lyricsCapsuleSlideDir = dir;
                                          });
                                        },
                                      ),
                                      // Left 46px edge tap->return & long-press->relative volume
                                      Positioned(
                                        left: 0,
                                        top: 0,
                                        bottom: 0,
                                        width: 46,
                                        child: _buildEdgeGestureZone(
                                          isLeft: true,
                                        ),
                                      ),
                                      // Right 46px edge tap->return & long-press->relative volume
                                      Positioned(
                                        right: 0,
                                        top: 0,
                                        bottom: 0,
                                        width: 46,
                                        child: _buildEdgeGestureZone(
                                          isLeft: false,
                                        ),
                                      ),
                                      // Vertical translucent relative volume indicator
                                      Positioned(
                                        left: _edgeVolOnLeft ? 14 : null,
                                        right: _edgeVolOnLeft ? null : 14,
                                        top: 0,
                                        bottom: 0,
                                        child: Center(
                                          child: _buildVerticalEdgeVolumeBar(
                                            accent,
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          ),

                        // Permanent Title-Expanded Mini-Disc Capsule in Lyrics Mode (`不可标题隐藏`)
                        if (settled && rawL > 0.20)
                          AnimatedPositioned(
                            duration: _lyricsCapsuleDragging
                                ? Duration.zero
                                : const Duration(milliseconds: 200),
                            curve: Curves.easeOutCubic,
                            left: capLeft,
                            top: capTop + _lyricsCapsuleDragY,
                            width: capW,
                            height: capH,
                            child: IgnorePointer(
                              ignoring: rawL < 0.72,
                              child: Opacity(
                                opacity: capsuleOpacity,
                                child: GestureDetector(
                                  behavior: HitTestBehavior.translucent,
                                  onVerticalDragStart: (_) {
                                    if (!_lyricsTitleScrubActive) {
                                      setState(
                                        () => _lyricsCapsuleDragging = true,
                                      );
                                    }
                                  },
                                  onVerticalDragUpdate: (d) {
                                    if (_lyricsTitleScrubActive) return;
                                    setState(() {
                                      _lyricsCapsuleDragging = true;
                                      _lyricsCapsuleDragY =
                                          (_lyricsCapsuleDragY +
                                                  d.delta.dy * 0.32)
                                              .clamp(-16.0, 16.0);
                                    });
                                  },
                                  onVerticalDragEnd: (d) {
                                    final dy = _lyricsCapsuleDragY;
                                    final vy = d.primaryVelocity ?? 0.0;
                                    setState(() {
                                      _lyricsCapsuleDragging = false;
                                      _lyricsCapsuleDragY = 0.0;
                                    });
                                    if (_lyricsTitleScrubActive) return;
                                    if (dy <= -8.0 || vy <= -260.0) {
                                      WindChimeHaptics.impact();
                                      setState(() {
                                        _lyricsCapsuleSlideDir = 1;
                                        _horizontalSlideDir = 1;
                                      });
                                      ref
                                          .read(playbackProvider.notifier)
                                          .hintTrackSwitchDirection(1);
                                      unawaited(rust_pb.nextTrack());
                                    } else if (dy >= 8.0 || vy >= 260.0) {
                                      WindChimeHaptics.impact();
                                      setState(() {
                                        _lyricsCapsuleSlideDir = -1;
                                        _horizontalSlideDir = -1;
                                      });
                                      ref
                                          .read(playbackProvider.notifier)
                                          .hintTrackSwitchDirection(-1);
                                      unawaited(rust_pb.prevTrack());
                                    }
                                  },
                                  onVerticalDragCancel: () {
                                    setState(() {
                                      _lyricsCapsuleDragging = false;
                                      _lyricsCapsuleDragY = 0.0;
                                    });
                                  },
                                  child: AgileMiniDiscCapsule(
                                    keyPrefix: 'agile_lyrics_disc',
                                    expanded: true,
                                    discOnRight: widget.discOnRight,
                                    hideHeroCoverAndIcon: rawL < 0.999,
                                    slideDirectionHint: _lyricsCapsuleSlideDir,
                                    onTitleScrubActiveChanged: (active) {
                                      if (_lyricsTitleScrubActive != active &&
                                          mounted) {
                                        setState(() {
                                          _lyricsTitleScrubActive = active;
                                          if (active) {
                                            _lyricsCapsuleDragY = 0.0;
                                          }
                                        });
                                      }
                                    },
                                    onTapCircle: () {
                                      WindChimeHaptics.impact();
                                      unawaited(rust_pb.togglePlayPause());
                                    },
                                    onTapInfoArea: () {
                                      WindChimeHaptics.tap();
                                      _exitLyricsMode();
                                    },
                                  ),
                                ),
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),

                // 3. Flying Open/Close Hero Circular Cover (locked to masterT)
                if (!settled && rawT > 0.001)
                  Positioned.fromRect(
                    rect: openHeroRect,
                    child: IgnorePointer(
                      child: Container(
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          boxShadow: [
                            BoxShadow(
                              color: Color.fromRGBO(0, 0, 0, 0.55 * clampedT),
                              offset: Offset(0, 22 * clampedT),
                              blurRadius: 60 * clampedT,
                            ),
                          ],
                        ),
                        child: _buildCircularSpinningVinyl(
                          coverPath: coverPath,
                          size: openHeroRect.width,
                          darkenOverlay: openHeroDarken,
                          shadows: null,
                        ),
                      ),
                    ),
                  ),

                // 4. Flying Open/Close Hero White Play/Pause Icon (locked to masterT)
                if (!settled && rawT > 0.001)
                  Positioned(
                    left: openHeroPlayPos.dx - openHeroPlaySize * 0.65,
                    top: openHeroPlayPos.dy - openHeroPlaySize * 0.65,
                    width: openHeroPlaySize * 1.3,
                    height: openHeroPlaySize * 1.3,
                    child: IgnorePointer(
                      child: Center(
                        child: Icon(
                          isPlaying
                              ? Icons.pause_rounded
                              : Icons.play_arrow_rounded,
                          size: openHeroPlaySize,
                          color: Colors.white,
                          shadows: [
                            Shadow(
                              color: Color.fromRGBO(
                                0,
                                0,
                                0,
                                0.55 * (1.0 - clampedT),
                              ),
                              offset: const Offset(0, 1),
                              blurRadius: 3,
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),

                // 5. Flying Default <-> Lyrics Morph Circular Cover
                if (showLyricsMorphHero)
                  Positioned.fromRect(
                    rect: morphCoverRect,
                    child: IgnorePointer(
                      child: Container(
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          boxShadow: [
                            BoxShadow(
                              color: Color.fromRGBO(
                                0,
                                0,
                                0,
                                0.52 * (1.0 - clampedL),
                              ),
                              offset: Offset(0, 18 * (1.0 - clampedL)),
                              blurRadius: 48 * (1.0 - clampedL),
                            ),
                          ],
                        ),
                        child: _buildCircularSpinningVinyl(
                          coverPath: coverPath,
                          size: morphCoverRect.width,
                          darkenOverlay: morphDarken,
                          shadows: null,
                        ),
                      ),
                    ),
                  ),

                // 6. Flying Default <-> Lyrics Morph Play/Pause Icon
                if (showLyricsMorphHero)
                  Positioned(
                    left: morphPlayPos.dx - morphPlaySize * 0.65,
                    top: morphPlayPos.dy - morphPlaySize * 0.65,
                    width: morphPlaySize * 1.3,
                    height: morphPlaySize * 1.3,
                    child: IgnorePointer(
                      child: Center(
                        child: Icon(
                          isPlaying
                              ? Icons.pause_rounded
                              : Icons.play_arrow_rounded,
                          size: morphPlaySize,
                          color: Colors.white,
                        ),
                      ),
                    ),
                  ),
              ],
            );

            if (settled) {
              return innerFullScreenStage;
            }
            if (rawT <= 0.001) {
              return const SizedBox.shrink();
            }

            return Stack(
              fit: StackFit.expand,
              children: [
                Positioned.fromRect(
                  rect: curRect,
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(curRadius),
                    child: Stack(
                      clipBehavior: Clip.none,
                      children: [
                        Positioned(
                          left: -curRect.left,
                          top: -curRect.top,
                          width: w,
                          height: h,
                          child: innerFullScreenStage,
                        ),
                      ],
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

/// Smooth left/right horizontal slide reel when skipping tracks on circular cover or lyrics.
class _AgileHorizontalCoverReel extends StatefulWidget {
  const _AgileHorizontalCoverReel({
    required this.trackId,
    required this.direction,
    required this.child,
  });

  final int trackId;
  final int direction;
  final Widget child;

  @override
  State<_AgileHorizontalCoverReel> createState() =>
      _AgileHorizontalCoverReelState();
}

class _AgileHorizontalCoverReelState extends State<_AgileHorizontalCoverReel>
    with SingleTickerProviderStateMixin {
  late final AnimationController _ctrl;
  Widget? _outgoing;
  int _activeDir = 1;

  @override
  void initState() {
    super.initState();
    _ctrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 280),
      value: 1.0,
    )..addStatusListener((status) {
        if (status == AnimationStatus.completed && mounted) {
          setState(() => _outgoing = null);
        }
      });
  }

  @override
  void didUpdateWidget(covariant _AgileHorizontalCoverReel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.trackId != widget.trackId) {
      _outgoing = oldWidget.child;
      _activeDir = widget.direction >= 0 ? 1 : -1;
      _ctrl.forward(from: 0.0);
    }
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_outgoing == null || _ctrl.isCompleted) {
      return widget.child;
    }

    return AnimatedBuilder(
      animation: _ctrl,
      builder: (context, _) {
        final t = Curves.easeOutCubic.transform(_ctrl.value.clamp(0.0, 1.0));
        final dir = _activeDir.toDouble();
        return Stack(
          fit: StackFit.passthrough,
          children: [
            FractionalTranslation(
              translation: Offset(-dir * 0.45 * t, 0),
              child: Opacity(
                opacity: (1.0 - t).clamp(0.0, 1.0),
                child: IgnorePointer(child: _outgoing!),
              ),
            ),
            FractionalTranslation(
              translation: Offset(dir * 0.45 * (1.0 - t), 0),
              child: Opacity(opacity: t.clamp(0.0, 1.0), child: widget.child),
            ),
          ],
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

/// Compact live audio signal path pill rendered directly beneath the progress bar.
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
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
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

/// Flowing dark ambient glowing backdrop extracted from the album cover's 3 dominant colors.
class _AgileAmbientGlowBackdrop extends StatefulWidget {
  const _AgileAmbientGlowBackdrop({
    required this.dominantColors,
    required this.accentColor,
    required this.active,
    required this.flowing,
  });

  final List<Color> dominantColors;
  final Color accentColor;
  final bool active;
  final bool flowing;

  @override
  State<_AgileAmbientGlowBackdrop> createState() =>
      _AgileAmbientGlowBackdropState();
}

class _AgileAmbientGlowBackdropState extends State<_AgileAmbientGlowBackdrop>
    with TickerProviderStateMixin {
  late final AnimationController _orbitCtrl;
  late final AnimationController _colorCtrl;

  late Color _fromA;
  late Color _fromB;
  late Color _fromC;
  late Color _toA;
  late Color _toB;
  late Color _toC;

  @override
  void initState() {
    super.initState();
    _orbitCtrl = AnimationController(
      vsync: this,
      duration: const Duration(seconds: 10),
    );
    _colorCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 650),
      value: 1.0,
    );
    final triad = _resolveTriad(widget.dominantColors, widget.accentColor);
    _fromA = _toA = triad.$1;
    _fromB = _toB = triad.$2;
    _fromC = _toC = triad.$3;
    if (widget.active && widget.flowing) {
      _orbitCtrl.repeat();
    }
  }

  @override
  void didUpdateWidget(covariant _AgileAmbientGlowBackdrop oldWidget) {
    super.didUpdateWidget(oldWidget);
    final shouldOrbit = widget.active && widget.flowing;
    if (shouldOrbit && !_orbitCtrl.isAnimating) {
      _orbitCtrl.repeat();
    } else if (!shouldOrbit && _orbitCtrl.isAnimating) {
      _orbitCtrl.stop(canceled: false);
    }

    final nextTriad = _resolveTriad(widget.dominantColors, widget.accentColor);
    if (nextTriad.$1 != _toA ||
        nextTriad.$2 != _toB ||
        nextTriad.$3 != _toC) {
      final t = Curves.easeInOutCubic.transform(_colorCtrl.value);
      _fromA = Color.lerp(_fromA, _toA, t) ?? _toA;
      _fromB = Color.lerp(_fromB, _toB, t) ?? _toB;
      _fromC = Color.lerp(_fromC, _toC, t) ?? _toC;
      _toA = nextTriad.$1;
      _toB = nextTriad.$2;
      _toC = nextTriad.$3;
      _colorCtrl.forward(from: 0.0);
    }
  }

  @override
  void dispose() {
    _orbitCtrl.dispose();
    _colorCtrl.dispose();
    super.dispose();
  }

  (Color, Color, Color) _resolveTriad(List<Color> raw, Color accent) {
    return (
      _lushDarkGlowTone(raw.isNotEmpty ? raw[0] : accent, accent, 0.0),
      _lushDarkGlowTone(raw.length > 1 ? raw[1] : accent, accent, 48.0),
      _lushDarkGlowTone(raw.length > 2 ? raw[2] : accent, accent, -58.0),
    );
  }

  Color _lushDarkGlowTone(Color raw, Color accent, double hueShiftFallback) {
    final hsl = HSLColor.fromColor(raw);
    if (hsl.saturation < 0.14) {
      final base = HSLColor.fromColor(accent);
      return HSLColor.fromAHSL(
        1.0,
        (base.hue + hueShiftFallback) % 360.0,
        base.saturation.clamp(0.45, 0.78),
        0.46,
      ).toColor();
    }
    return hsl
        .withSaturation(hsl.saturation.clamp(0.55, 0.90))
        .withLightness(hsl.lightness.clamp(0.42, 0.58))
        .toColor();
  }

  @override
  Widget build(BuildContext context) {
    final disableAnim = MediaQuery.disableAnimationsOf(context);
    return RepaintBoundary(
      child: AnimatedBuilder(
        animation: Listenable.merge([_orbitCtrl, _colorCtrl]),
        builder: (context, _) {
          final ct = Curves.easeInOutCubic.transform(_colorCtrl.value);
          return CustomPaint(
            size: Size.infinite,
            painter: _AmbientGlowPainter(
              phase: disableAnim ? 0.0 : _orbitCtrl.value,
              colorA: Color.lerp(_fromA, _toA, ct) ?? _toA,
              colorB: Color.lerp(_fromB, _toB, ct) ?? _toB,
              colorC: Color.lerp(_fromC, _toC, ct) ?? _toC,
            ),
          );
        },
      ),
    );
  }
}

class _AmbientGlowPainter extends CustomPainter {
  const _AmbientGlowPainter({
    required this.phase,
    required this.colorA,
    required this.colorB,
    required this.colorC,
  });

  final double phase;
  final Color colorA;
  final Color colorB;
  final Color colorC;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    canvas.drawRect(rect, Paint()..color = const Color(0xFF060609));

    final double theta = phase * math.pi * 2.0;
    final double w = size.width;
    final double h = size.height;

    void drawOrb(Offset center, double radius, Color color, double alpha) {
      final paint = Paint()
        ..blendMode = BlendMode.screen
        ..shader = RadialGradient(
          colors: [
            color.withValues(alpha: alpha),
            color.withValues(alpha: alpha * 0.52),
            color.withValues(alpha: alpha * 0.14),
            color.withValues(alpha: 0.0),
          ],
          stops: const [0.0, 0.36, 0.72, 1.0],
        ).createShader(Rect.fromCircle(center: center, radius: radius));
      canvas.drawCircle(center, radius, paint);
    }

    drawOrb(
      Offset(
        w * (0.34 + 0.30 * math.cos(theta)),
        h * (0.28 + 0.16 * math.sin(theta * 1.0)),
      ),
      w * 0.92,
      colorA,
      0.58,
    );
    drawOrb(
      Offset(
        w * (0.68 + 0.28 * math.sin(theta + 1.35)),
        h * (0.44 + 0.18 * math.cos(theta - 0.6)),
      ),
      w * 0.86,
      colorB,
      0.50,
    );
    drawOrb(
      Offset(
        w * (0.46 + 0.32 * math.cos(theta - 2.2)),
        h * (0.68 + 0.14 * math.sin(theta + 0.9)),
      ),
      w * 0.84,
      colorC,
      0.44,
    );

    final scrim = Paint()
      ..shader = const LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        stops: [0.0, 0.45, 1.0],
        colors: [
          Color.fromRGBO(0, 0, 0, 0.22),
          Color.fromRGBO(0, 0, 0, 0.12),
          Color.fromRGBO(0, 0, 0, 0.48),
        ],
      ).createShader(rect);
    canvas.drawRect(rect, scrim);
  }

  @override
  bool shouldRepaint(covariant _AmbientGlowPainter oldDelegate) {
    return oldDelegate.phase != phase ||
        oldDelegate.colorA != colorA ||
        oldDelegate.colorB != colorB ||
        oldDelegate.colorC != colorC;
  }
}

/// Isolated 5Hz `3px` white hairline fill + `11×11` knob on scrub.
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

/// Apple Music-style large bold left-aligned lyrics stage with optical distance blur,
/// top/bottom alpha feather fade, horizontal swipe track skip, and manual-scroll unblur!
class _AgileAppleMusicLyricsPane extends ConsumerStatefulWidget {
  const _AgileAppleMusicLyricsPane({
    super.key,
    required this.onExitToDefault,
    required this.onSwitchTrack,
  });

  final VoidCallback onExitToDefault;
  final ValueChanged<int> onSwitchTrack;

  @override
  ConsumerState<_AgileAppleMusicLyricsPane> createState() =>
      _AgileAppleMusicLyricsPaneState();
}

class _AgileAppleMusicLyricsPaneState
    extends ConsumerState<_AgileAppleMusicLyricsPane> {
  final ScrollController _scrollController = ScrollController();
  int _lastActive = -1;
  int? _lastTrackId;
  double _lastFontSize = -1;
  bool _hasInitialScroll = false;

  // Horizontal swipe track skip state
  double _dragDx = 0.0;
  int _slideDir = 1;

  // Temporarily clear blur for 2.5s whenever user manually browses lyrics
  bool _userScrolling = false;
  Timer? _unblurTimer;

  @override
  void dispose() {
    _unblurTimer?.cancel();
    _scrollController.dispose();
    super.dispose();
  }

  void _onUserScrollActivity() {
    if (!_userScrolling) {
      setState(() => _userScrolling = true);
    }
    _unblurTimer?.cancel();
    _unblurTimer = Timer(const Duration(milliseconds: 2500), () {
      if (mounted && _userScrolling) {
        setState(() => _userScrolling = false);
      }
    });
  }

  int _findActiveIndex(List<LyricLineDto> lines, int posMs) {
    if (lines.isEmpty) return -1;
    int active = -1;
    bool hasTimestamp = false;
    for (int i = 0; i < lines.length; i++) {
      final t = lines[i].timeMs?.toInt();
      if (t == null) continue;
      hasTimestamp = true;
      if (t <= posMs + 150) {
        active = i;
      } else {
        break;
      }
    }
    return hasTimestamp ? active : -1;
  }

  List<double> _measureRowTops({
    required List<LyricLineDto> lines,
    required double maxWidth,
    required double activeSize,
    required double inactiveSize,
    required int activeIdx,
    required TextScaler textScaler,
    required TextDirection textDirection,
    required TextStyle baseStyle,
  }) {
    final tops = List<double>.filled(lines.length + 1, 0.0);
    final usableW = math.max(80.0, maxWidth - 88.0); // 44px L/R safe edge pad
    double cursor = 72.0;
    for (int i = 0; i < lines.length; i++) {
      tops[i] = cursor;
      final line = lines[i];
      final isAct = i == activeIdx;
      final mainPainter = TextPainter(
        text: TextSpan(
          text: line.text,
          style: baseStyle.copyWith(
            fontSize: isAct ? activeSize : inactiveSize,
            fontWeight: isAct ? FontWeight.w800 : FontWeight.w700,
            height: 1.24,
          ),
        ),
        textAlign: TextAlign.left,
        textDirection: textDirection,
        textScaler: textScaler,
      )..layout(maxWidth: usableW);
      double rowH = mainPainter.height + 24.0;
      if (line.translation != null && line.translation!.trim().isNotEmpty) {
        final trPainter = TextPainter(
          text: TextSpan(
            text: line.translation!.trim(),
            style: baseStyle.copyWith(
              fontSize: math.max(13.0, inactiveSize - 6.0),
              height: 1.3,
              fontWeight: FontWeight.w600,
            ),
          ),
          textAlign: TextAlign.left,
          textDirection: textDirection,
          textScaler: textScaler,
        )..layout(maxWidth: usableW);
        rowH += 5.0 + trPainter.height;
      }
      cursor += rowH;
    }
    tops[lines.length] = cursor;
    return tops;
  }

  Widget _wrapHorizontalSwipe(Widget child, int trackId) {
    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      onHorizontalDragUpdate: (d) {
        setState(() {
          _dragDx = (_dragDx + d.delta.dx).clamp(-120.0, 120.0);
        });
      },
      onHorizontalDragEnd: (d) {
        final dx = _dragDx;
        final vx = d.primaryVelocity ?? 0.0;
        if (dx <= -56.0 || (dx <= -26.0 && vx <= -340.0)) {
          WindChimeHaptics.impact();
          setState(() {
            _slideDir = 1;
            _dragDx = 0.0;
          });
          widget.onSwitchTrack(1);
          ref.read(playbackProvider.notifier).hintTrackSwitchDirection(1);
          unawaited(rust_pb.nextTrack());
        } else if (dx >= 56.0 || (dx >= 26.0 && vx >= 340.0)) {
          WindChimeHaptics.impact();
          setState(() {
            _slideDir = -1;
            _dragDx = 0.0;
          });
          widget.onSwitchTrack(-1);
          ref.read(playbackProvider.notifier).hintTrackSwitchDirection(-1);
          unawaited(rust_pb.prevTrack());
        } else {
          setState(() => _dragDx = 0.0);
        }
      },
      onHorizontalDragCancel: () => setState(() => _dragDx = 0.0),
      child: AnimatedContainer(
        duration: _dragDx.abs() > 0.1
            ? Duration.zero
            : const Duration(milliseconds: 220),
        curve: Curves.easeOutCubic,
        transform: Matrix4.translationValues(_dragDx, 0.0, 0.0),
        child: _AgileHorizontalCoverReel(
          trackId: trackId,
          direction: _slideDir,
          child: child,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final lyricsState = ref.watch(trackLyricsProvider);
    final posMs = ref.watch(
      playbackPositionProvider.select((s) => s.positionMs),
    );
    final fontSize = ref.watch(uiPrefsProvider.select((s) => s.lyricsFontSize));
    final currentTrackId = ref.watch(
      playbackProvider.select((s) => s.track?.id ?? 0),
    );
    final l10n = ref.watch(windChimeL10nProvider);

    final data = lyricsState.data;
    final lines = data?.lines ?? const <LyricLineDto>[];
    final activeIdx = _findActiveIndex(lines, posMs);

    final double activeSize = (fontSize + 9.0).clamp(24.0, 34.0);
    final double inactiveSize = (fontSize + 4.0).clamp(19.0, 28.0);

    if (!lyricsState.hasLyrics) {
      return _wrapHorizontalSwipe(
        GestureDetector(
          key: ValueKey<String>('agile_lyrics_empty_$currentTrackId'),
          behavior: HitTestBehavior.opaque,
          onTap: () {
            WindChimeHaptics.tap();
            widget.onExitToDefault();
          },
          child: Center(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 48),
              child: Text(
                l10n.lyricsEmptyPlaceholder,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: inactiveSize.clamp(18.0, 24.0),
                  fontWeight: FontWeight.w600,
                  color: Colors.white.withValues(alpha: 0.60),
                ),
              ),
            ),
          ),
        ),
        currentTrackId,
      );
    }

    return _wrapHorizontalSwipe(
      LayoutBuilder(
        key: ValueKey<String>('agile_lyrics_list_$currentTrackId'),
        builder: (context, constraints) {
          final h = constraints.maxHeight;
          final topFadeStop = h > 0 ? (68.0 / h).clamp(0.05, 0.22) : 0.14;
          final botFadeStop = h > 0 ? (78.0 / h).clamp(0.06, 0.25) : 0.16;

          final rowTops = _measureRowTops(
            lines: lines,
            maxWidth: constraints.maxWidth,
            activeSize: activeSize,
            inactiveSize: inactiveSize,
            activeIdx: activeIdx,
            textScaler: MediaQuery.textScalerOf(context),
            textDirection: Directionality.of(context),
            baseStyle: DefaultTextStyle.of(context).style,
          );

          final trackChanged = _lastTrackId != data?.trackId;
          final fontChanged = (_lastFontSize - fontSize).abs() > 0.1;
          final idxChanged = activeIdx != _lastActive;
          if (activeIdx >= 0 &&
              (!_hasInitialScroll ||
                  trackChanged ||
                  fontChanged ||
                  (idxChanged && !_userScrolling))) {
            final jumpNow = !_hasInitialScroll || trackChanged || fontChanged;
            _hasInitialScroll = true;
            _lastTrackId = data?.trackId;
            _lastFontSize = fontSize;
            _lastActive = activeIdx;
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (!mounted || !_scrollController.hasClients) return;
              final viewport = _scrollController.position.viewportDimension;
              final maxScroll = _scrollController.position.maxScrollExtent;
              final rowMid = (rowTops[activeIdx] + rowTops[activeIdx + 1]) * 0.5;
              final target = (rowMid - viewport * 0.34).clamp(0.0, maxScroll);
              if (jumpNow) {
                _scrollController.jumpTo(target);
              } else {
                unawaited(
                  _scrollController.animateTo(
                    target,
                    duration: const Duration(milliseconds: 340),
                    curve: Curves.easeOutCubic,
                  ),
                );
              }
            });
          }

          return ShaderMask(
            blendMode: BlendMode.dstIn,
            shaderCallback: (bounds) => LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              stops: [0.0, topFadeStop, 1.0 - botFadeStop, 1.0],
              colors: const [
                Colors.transparent,
                Colors.white,
                Colors.white,
                Colors.transparent,
              ],
            ).createShader(bounds),
            child: NotificationListener<ScrollNotification>(
              onNotification: (n) {
                if (n is ScrollStartNotification && n.dragDetails != null) {
                  _onUserScrollActivity();
                } else if (n is ScrollUpdateNotification &&
                    n.dragDetails != null) {
                  _onUserScrollActivity();
                }
                return false;
              },
              child: ListView.builder(
                controller: _scrollController,
                physics: const BouncingScrollPhysics(
                  parent: AlwaysScrollableScrollPhysics(),
                ),
                padding: const EdgeInsets.only(top: 72, bottom: 120),
                itemCount: lines.length,
                itemBuilder: (context, index) {
                  final line = lines[index];
                  final isActive = index == activeIdx;
                  final int dist = activeIdx >= 0
                      ? (index - activeIdx).abs()
                      : 0;
                  final double blurSigma = (_userScrolling || isActive)
                      ? 0.0
                      : (dist * 1.15).clamp(0.0, 4.2);
                  final double lineOpacity = isActive
                      ? 1.0
                      : (_userScrolling
                            ? 0.72
                            : (0.48 - math.min(dist, 4) * 0.055).clamp(
                                0.24,
                                0.46,
                              ));
                  final ms = line.timeMs?.toInt();

                  Widget rowContent = Padding(
                    padding: const EdgeInsets.symmetric(
                      vertical: 12,
                      horizontal: 44,
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        AnimatedDefaultTextStyle(
                          duration: const Duration(milliseconds: 220),
                          curve: Curves.easeOutCubic,
                          style: TextStyle(
                            fontSize: isActive ? activeSize : inactiveSize,
                            height: 1.24,
                            fontWeight: isActive
                                ? FontWeight.w800
                                : FontWeight.w700,
                            letterSpacing: -0.2,
                            color: Colors.white.withValues(alpha: lineOpacity),
                            shadows: isActive
                                ? [
                                    Shadow(
                                      color: Colors.white.withValues(
                                        alpha: 0.26,
                                      ),
                                      blurRadius: 16,
                                    ),
                                  ]
                                : null,
                          ),
                          child: Text(line.text, textAlign: TextAlign.left),
                        ),
                        if (line.translation != null &&
                            line.translation!.trim().isNotEmpty)
                          Padding(
                            padding: const EdgeInsets.only(top: 5),
                            child: Text(
                              line.translation!.trim(),
                              textAlign: TextAlign.left,
                              style: TextStyle(
                                fontSize: math.max(13.0, inactiveSize - 6.0),
                                height: 1.3,
                                fontWeight: FontWeight.w600,
                                color: Colors.white.withValues(
                                  alpha: isActive ? 0.74 : lineOpacity * 0.80,
                                ),
                              ),
                            ),
                          ),
                      ],
                    ),
                  );

                  if (blurSigma > 0.05) {
                    rowContent = ImageFiltered(
                      imageFilter: ImageFilter.blur(
                        sigmaX: blurSigma,
                        sigmaY: blurSigma,
                      ),
                      child: rowContent,
                    );
                  }

                  return GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: ms == null
                        ? () {
                            WindChimeHaptics.tap();
                            widget.onExitToDefault();
                          }
                        : () {
                            WindChimeHaptics.tap();
                            unawaited(
                              ref
                                  .read(engineControllerProvider)
                                  .seekAndSync(ms),
                            );
                          },
                    child: rowContent,
                  );
                },
              ),
            ),
          );
        },
      ),
      currentTrackId,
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
