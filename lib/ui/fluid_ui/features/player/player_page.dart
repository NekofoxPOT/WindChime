import 'dart:async';
import 'dart:math' as math;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:windchime/core/platform/platform_bridge.dart';
import 'package:windchime/core/platform/windchime_haptics.dart';
import 'package:windchime/core/state/navigation_state.dart';
import 'package:windchime/core/state/windchime_state.dart';
import 'package:windchime/ui/fluid_ui/theme/windchime_glass_theme.dart';
import 'package:windchime/core/l10n/windchime_l10n.dart';
import 'package:windchime/ui/fluid_ui/theme/windchime_motion.dart';
import 'package:windchime/ui/fluid_ui/widgets/capsule_progress_bar.dart';
import 'package:windchime/ui/fluid_ui/widgets/feather_mask.dart';
import 'package:windchime/ui/fluid_ui/widgets/glass_container.dart';
import 'package:windchime/ui/fluid_ui/widgets/marquee_text.dart';
import 'package:windchime/ui/fluid_ui/widgets/tactile_glass_button.dart';
import 'package:windchime/ui/fluid_ui/widgets/windchime_icons.dart';
import 'package:windchime/ui/fluid_ui/features/player/play_pause_morph_icon.dart';
import 'package:windchime/ui/fluid_ui/features/player/player_lyrics_stage.dart';
import 'package:windchime/src/rust/api/commands/playback.dart' as rust_pb;
import 'package:windchime/src/rust/api/dto.dart';

/// Page 1: 1:1 Native Liquid Glass Now-Playing Screen reproducing `glass_ui/player/`:
///
/// - Zero 5Hz rebuilds: progress bar lives in its own isolated `_PlayerProgressBarSlot`.
/// - Upper 50%: full-size cover `min(W, 0.90 * halfHeight)` with circular brief upright
///   snap-back on track switch (`切歌短暂回正特性`).
/// - Lower 50%:
///   1. `90% × 120px` header: left `fit-content` (max `50%`) borderless-glow Title & Artist
///      pills with `8s linear infinite` continuous marquee; right-aligned `40→150px` sliding
///      volume morph capsule + `40×40` stopwatch sleep timer.
///   2. `90%` centered 5-key transport row (`10% / 20% / 30% / 20% / 10%` with 5% outer
///      margins), exact circular hit-testing on the 3 major buttons, outer-circle-clipped
///      Play/Pause `250%` sliding morph, and play-mode switch toast notifications.
///   3. `90% × 25px` double-capsule progress bar with `100ms ease` tap-jump & reset glide.
class WindChimePlayerPage extends ConsumerStatefulWidget {
  const WindChimePlayerPage({super.key});

  @override
  ConsumerState<WindChimePlayerPage> createState() =>
      _WindChimePlayerPageState();
}

class _WindChimePlayerPageState extends ConsumerState<WindChimePlayerPage> {
  final GlobalKey _sleepBtnKey = GlobalKey();
  HardwareVolumeSnapshot _hwVolume = const HardwareVolumeSnapshot(
    current: 8,
    max: 15,
  );
  StreamSubscription<HardwareVolumeSnapshot>? _hwVolSub;
  double _heartScale = 1.0;
  bool _volumePressed = false;
  bool _volumeDragging = false;
  DateTime _lastLocalVolumeEditAt = DateTime.fromMillisecondsSinceEpoch(0);
  int? _queuedVolumeWrite;
  bool _volumeWriteInFlight = false;
  ProviderSubscription<int?>? _trackIdSub;
  ProviderSubscription<LyricsSourcePriorityDto>? _lyricsPrioritySub;

  @override
  void initState() {
    super.initState();
    _hwVolSub = WindChimePlatformBridge.instance.hardwareVolumeChanges.listen((
      snap,
    ) {
      if (!mounted) return;
      // Strictly ignore async OS echo callbacks during or right after local drag/tap
      // so stale intermediate values NEVER snap the capsule backwards ("UI 抽风").
      if (_volumeDragging ||
          DateTime.now().difference(_lastLocalVolumeEditAt) <
              const Duration(milliseconds: 350)) {
        return;
      }
      if (snap.current == _hwVolume.current &&
          snap.max == _hwVolume.max &&
          snap.min == _hwVolume.min) {
        return;
      }
      WindChimeHaptics.tick();
      setState(() => _hwVolume = snap);
    });
    unawaited(_syncInitialVolume());

    // Keep track lyrics synchronized with active track & priority preference.
    // Tracks without embedded/LRC lyrics stay on the Lyrics view displaying "...静听松风寒...".
    _trackIdSub = ref.listenManual<int?>(
      playbackProvider.select((s) => s.track?.id),
      (_, nextTrackId) {
        final priority = ref.read(uiPrefsProvider).lyricsPriority;
        unawaited(
          ref.read(trackLyricsProvider.notifier).loadForTrack(
                nextTrackId,
                priority,
              ),
        );
      },
    );
    _lyricsPrioritySub = ref.listenManual<LyricsSourcePriorityDto>(
      uiPrefsProvider.select((s) => s.lyricsPriority),
      (_, nextPriority) {
        final trackId = ref.read(playbackProvider).track?.id;
        if (trackId == null) return;
        unawaited(
          ref.read(trackLyricsProvider.notifier).loadForTrack(
                trackId,
                nextPriority,
                forceReload: true,
              ),
        );
      },
    );
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final trackId = ref.read(playbackProvider).track?.id;
      final priority = ref.read(uiPrefsProvider).lyricsPriority;
      if (trackId != null) {
        unawaited(
          ref.read(trackLyricsProvider.notifier).loadForTrack(
                trackId,
                priority,
              ),
        );
      }
    });
  }

  void _enqueueVolumeWrite(int level) {
    _queuedVolumeWrite = level;
    if (_volumeWriteInFlight) return;
    _volumeWriteInFlight = true;
    unawaited(_drainVolumeWrites());
  }

  Future<void> _drainVolumeWrites() async {
    try {
      while (_queuedVolumeWrite != null) {
        final target = _queuedVolumeWrite!;
        _queuedVolumeWrite = null;
        await WindChimePlatformBridge.instance.setSystemVolume(target);
      }
    } finally {
      _volumeWriteInFlight = false;
    }
  }

  Future<void> _syncInitialVolume() async {
    final snap = await WindChimePlatformBridge.instance.getSystemVolume();
    if (!mounted) return;
    setState(() => _hwVolume = snap);
  }

  @override
  void dispose() {
    _trackIdSub?.close();
    _lyricsPrioritySub?.close();
    _hwVolSub?.cancel();
    unawaited(
      WindChimePlatformBridge.instance.setHardwareVolumeObservation(false),
    );
    super.dispose();
  }

  Future<void> _setVolumeExpanded(bool expanded) async {
    final currentExpanded = ref
        .read(shellNavigationProvider)
        .volumeCapsuleExpanded;
    if (currentExpanded == expanded) return;
    ref.read(shellNavigationProvider.notifier).setVolumeExpanded(expanded);
    final snap = await WindChimePlatformBridge.instance
        .setHardwareVolumeObservation(expanded);
    if (!mounted) return;
    setState(() => _hwVolume = snap);
  }

  Future<void> _cyclePlayMode(PlayModeDto current, WindChimeL10n l10n) async {
    WindChimeHaptics.tap();
    // Exact original `play_taskbar_index.html:173-176` cycle order & toast strings
    final next = switch (current) {
      PlayModeDto.listLoop => PlayModeDto.singleLoop,
      PlayModeDto.singleLoop => PlayModeDto.shuffle,
      PlayModeDto.shuffle => PlayModeDto.sequential,
      PlayModeDto.sequential => PlayModeDto.listLoop,
    };
    ref.read(toastProvider.notifier).show(l10n.playModeLabel(next));
    await rust_pb.setPlayMode(mode: next);
  }

  Future<void> _toggleFavoriteWithBounce(bool currentlyFavorite) async {
    WindChimeHaptics.tap();
    // Heart emotional bounce: like 1.0 -> 1.2 -> 1.0; unlike 1.0 -> 0.8 -> 1.0 (`update.js:179-189`)
    setState(() => _heartScale = currentlyFavorite ? 0.80 : 1.20);
    unawaited(ref.read(engineControllerProvider).toggleCurrentFavorite());
    await Future<void>.delayed(const Duration(milliseconds: 150));
    if (mounted) {
      setState(() => _heartScale = 1.0);
    }
  }

  @override
  Widget build(BuildContext context) {
    // Strictly select discrete playback fields — NEVER rebuild Page 1 at 5Hz!
    final track = ref.watch(playbackProvider.select((s) => s.track));
    final isPlaying = ref.watch(playbackProvider.select((s) => s.isPlaying));
    final playMode = ref.watch(playbackProvider.select((s) => s.playMode));
    final isFavorite = ref.watch(playbackProvider.select((s) => s.isFavorite));
    final coverPath = ref.watch(
      playbackProvider.select((s) => s.activeMediumCoverPath),
    );
    final sleepActive = ref.watch(sleepTimerProvider.select((s) => s.active));
    final volumeExpanded = ref.watch(
      shellNavigationProvider.select((s) => s.volumeCapsuleExpanded),
    );
    final showLyrics = ref.watch(
      shellNavigationProvider.select((s) => s.playerLyricsVisible),
    );
    final lyricsDirection = ref.watch(
      shellNavigationProvider.select((s) => s.playerLyricsDirection),
    );
    final trackSwitchDirection = ref.watch(
      playbackProvider.select((s) => s.trackSwitchDirection),
    );
    final coverPrefs = ref.watch(
      uiPrefsProvider.select(
        (s) => (
          tapToggle: s.tapCoverToggleLyrics,
          swipeAction: s.coverSwipeAction,
        ),
      ),
    );
    final glass = WindChimeGlassTheme.of(context);
    final l10n = ref.watch(windChimeL10nProvider);

    final media = MediaQuery.of(context);
    final topInset = media.padding.top;
    final bottomInset = media.padding.bottom;

    final hasTrack = track != null;
    final title = track?.title ?? l10n.unknownTrack;
    final artist = hasTrack
        ? l10n.localizeArtist(track.artistDisplay)
        : l10n.unknownArtist;

    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      onTap: () {
        if (volumeExpanded) {
          unawaited(_setVolumeExpanded(false));
        }
      },
      child: Padding(
        padding: EdgeInsets.fromLTRB(
          0,
          topInset + 8,
          0,
          bottomInset + 82, // Exact clearance above 50px single-row taskbar
        ),
        child: LayoutBuilder(
          builder: (context, constraints) {
            final width = constraints.maxWidth;
            final height = constraints.maxHeight;
            final contentWidth = (width * 0.90).clamp(280.0, 520.0);
            final halfHeight = height * 0.50;
            // Exact CSS `meta_img.css:30-33`: `min(100cqw, 100cqh, 90%)` = `min(W, 0.90 * halfHeight)`
            final coverSize = math
                .min(width, halfHeight * 0.90)
                .clamp(160.0, 420.0);

            return Column(
              children: [
                // ===========================================================
                // Upper 50%: Swipeable Album Cover <-> Staggered Lyrics Stage
                // ===========================================================
                WindChimePlayerCoverLyricsStage(
                  width: width,
                  height: halfHeight,
                  contentWidth: contentWidth,
                  coverSize: coverSize,
                  coverPath: coverPath,
                  isPlaying: isPlaying,
                  trackId: track?.id,
                  trackSwitchDirection: trackSwitchDirection,
                  showLyrics: showLyrics,
                  transitionDirection: lyricsDirection,
                  tapCoverToggleLyrics: coverPrefs.tapToggle,
                  coverSwipeAction: coverPrefs.swipeAction,
                  onRequestSwitchTrack: (dir) {
                    if (!hasTrack) return;
                    ref
                        .read(playbackProvider.notifier)
                        .hintTrackSwitchDirection(dir);
                    if (dir >= 0) {
                      unawaited(rust_pb.nextTrack());
                    } else {
                      unawaited(rust_pb.prevTrack());
                    }
                  },
                  onRequestToggleLyrics: (nextVisible, direction) {
                    if (volumeExpanded) {
                      unawaited(_setVolumeExpanded(false));
                    }
                    ref
                        .read(shellNavigationProvider.notifier)
                        .setPlayerLyricsVisible(
                          nextVisible,
                          direction: direction,
                        );
                  },
                ),

                // ===========================================================
                // Lower 50%: Title + Inline Tools | 5-Key Transport | Progress
                // ===========================================================
                SizedBox(
                  height: halfHeight,
                  width: width,
                  child: Column(
                    children: [
                      // 1. Title/Artist (left fit-content pills) + Volume & Sleep (right)
                      SizedBox(
                        width: contentWidth,
                        height: 112,
                        child: _buildTitleAndToolsRow(
                          glass: glass,
                          l10n: l10n,
                          contentWidth: contentWidth,
                          title: title,
                          artist: artist,
                          volumeExpanded: volumeExpanded,
                          sleepActive: sleepActive,
                        ),
                      ),

                      // 2. 5-Control Transport Row (`90%` centered: 5% left + 5% right margins!)
                      Expanded(
                        child: _buildTransportRow(
                          glass: glass,
                          l10n: l10n,
                          hasTrack: hasTrack,
                          isPlaying: isPlaying,
                          playMode: playMode,
                          isFavorite: isFavorite,
                          rowWidth: contentWidth,
                        ),
                      ),

                      // 3. Isolated 5Hz Bottom Double-Capsule Progress Bar (`90% × 25px`)
                      SizedBox(
                        width: contentWidth,
                        child: const _PlayerProgressBarSlot(),
                      ),
                    ],
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }

  /// Exact `player_controller_title` layout (`title.css`, `vol_control.css`, `sleep_timer.css`)
  /// upgraded with screen-width & text-length adaptive sizing (`computePlayerHeaderLayout`):
  /// - Title sits at `top: 0..40` cleanly 5px above Volume/Sleep (`top: 45..85`, centered with
  ///   Artist `top: 50..80`), preventing any vertical glass-border collision.
  /// - Artist pill and expanded Volume capsule dynamically negotiate width based on measured
  ///   artist length and screen width with strict tablet upper caps and narrow-phone minimums,
  ///   guaranteeing zero overlap even during peak `jelly` overshoot!
  Widget _buildTitleAndToolsRow({
    required WindChimeGlassTheme glass,
    required WindChimeL10n l10n,
    required double contentWidth,
    required String title,
    required String artist,
    required bool volumeExpanded,
    required bool sleepActive,
  }) {
    final textScaler = MediaQuery.textScalerOf(context);
    final textDirection = Directionality.of(context);
    final defaultStyle = DefaultTextStyle.of(context).style;
    final titleStyle = TextStyle(
      fontSize: 16,
      fontWeight: FontWeight.w700,
      color: glass.foregroundStrongColor,
    );
    final artistStyle = TextStyle(
      fontSize: 12,
      fontWeight: FontWeight.w600,
      color: glass.foregroundColor,
    );

    final naturalTitleW =
        _measureSingleLineWidth(
          text: title,
          style: defaultStyle.merge(titleStyle),
          textScaler: textScaler,
          textDirection: textDirection,
        ) +
        28.0;
    final naturalArtistW =
        _measureSingleLineWidth(
          text: artist,
          style: defaultStyle.merge(artistStyle),
          textScaler: textScaler,
          textDirection: textDirection,
        ) +
        28.0;

    final layout = computePlayerHeaderLayout(
      contentWidth: contentWidth,
      naturalTitlePillWidth: naturalTitleW,
      naturalArtistPillWidth: naturalArtistW,
      volumeExpanded: volumeExpanded,
    );

    return Stack(
      clipBehavior: Clip.none,
      children: [
        // Top-left adaptive fit-content Title capsule (`top: 0, height: 40, padding: 0 12.5`)
        Positioned(
          top: 0,
          left: 0,
          child: AnimatedContainer(
            duration: WindChimeMotion.standard,
            curve: Curves.easeOutCubic,
            constraints: BoxConstraints(maxWidth: layout.titleMaxWidth),
            child: WindChimeTactileButton(
              useGlassContainer: true,
              material: WindChimeGlassMaterial.borderlessGlow,
              borderRadius: BorderRadius.circular(20),
              height: 40,
              minTouchSize: 40,
              padding: const EdgeInsets.symmetric(horizontal: 12.5),
              pressedScale: WindChimeMotion.scaleButtonPress,
              onTap: () => ref
                  .read(shellNavigationProvider.notifier)
                  .jumpToQueueCentered(),
              builder: (_, _, _) => WindChimeMarqueeText(
                text: title,
                featherPreset: WindChimeFeatherPreset.horizontal30,
                style: titleStyle,
              ),
            ),
          ),
        ),

        // Below title: adaptive fit-content Artist capsule (`top: 50, height: 30, padding: 0 12.5`).
        // Smoothly yields ahead of the expanding volume bar (`Curves.easeOutQuart`) so long
        // artist names never collide with the volume slider on any screen width!
        Positioned(
          top: 50,
          left: 0,
          child: AnimatedContainer(
            duration: WindChimeMotion.standard,
            curve: Curves.easeOutQuart,
            constraints: BoxConstraints(maxWidth: layout.artistMaxWidth),
            child: WindChimeTactileButton(
              useGlassContainer: true,
              material: WindChimeGlassMaterial.borderlessGlow,
              borderRadius: BorderRadius.circular(15),
              height: 30,
              minTouchSize: 30,
              padding: const EdgeInsets.symmetric(horizontal: 12.5),
              pressedScale: WindChimeMotion.scaleButtonPress,
              onTap: () => ref
                  .read(shellNavigationProvider.notifier)
                  .jumpToQueueCentered(),
              builder: (_, _, _) => WindChimeMarqueeText(
                text: artist,
                featherPreset: WindChimeFeatherPreset.horizontal30,
                style: artistStyle,
              ),
            ),
          ),
        ),

        // Right (`top: 45, right: 50`): Adaptive Sliding Morph Volume Capsule
        Positioned(
          top: 45,
          right: 50,
          child: _buildMorphingVolumeCapsule(
            glass: glass,
            expanded: volumeExpanded,
            expandedWidth: layout.volumeExpandedWidth,
          ),
        ),

        // Far-right (`top: 45, right: 0`): Circular Sleep Timer Button (centered vertically with Artist)
        // Hidden throughout the one-shot button-to-panel morph so ONLY the morphing glass shell renders.
        Positioned(
          top: 45,
          right: 0,
          child: Consumer(
            builder: (context, ref, child) {
              final morphedOut = ref.watch(
                shellNavigationProvider.select(
                  (s) => s.renderedModal == ActiveModalKind.sleepTimer,
                ),
              );
              return IgnorePointer(
                ignoring: morphedOut,
                child: Opacity(opacity: morphedOut ? 0.0 : 1.0, child: child),
              );
            },
            child: WindChimeTactileButton(
              key: _sleepBtnKey,
              useGlassContainer: true,
              width: 40,
              height: 40,
              minTouchSize: 40,
              circularHitTest: true,
              borderRadius: BorderRadius.circular(20),
              isActive: sleepActive,
              pressedScale: WindChimeMotion.scaleButtonPress,
              semanticLabel: l10n.sleepTimer,
              onTap: () {
                WindChimeHaptics.tap();
                Rect? originRect;
                final box =
                    _sleepBtnKey.currentContext?.findRenderObject() as RenderBox?;
                if (box != null && box.hasSize) {
                  originRect = box.localToGlobal(Offset.zero) & box.size;
                }
                ref
                    .read(shellNavigationProvider.notifier)
                    .openModal(ActiveModalKind.sleepTimer, originRect: originRect);
              },
              builder: (_, fg, _) => WindChimeIcon(
                WindChimeIconData.sleepTimer,
                size: 20,
                color: sleepActive ? glass.accentColor : fg,
              ),
            ),
          ),
        ),
      ],
    );
  }

  /// Clean single-curve morphing volume capsule (`vol_control.css`) with ZERO secondary
  /// leftward bounce:
  /// - Outer glass capsule springs `40px -> expandedWidth` (`300ms jelly`).
  /// - Fill bar (`AnimatedFractionallySizedBox`) + volume number are pinned via `Positioned.fill`
  ///   so they track the exact live capsule width in 100% lockstep (zero left gap on overshoot,
  ///   zero conflicting inner `AnimatedPositioned` width oscillation!).
  /// - Speaker icon slides smoothly right off-edge (`0 -> -40`) and fades out cleanly.
  Widget _buildMorphingVolumeCapsule({
    required WindChimeGlassTheme glass,
    required bool expanded,
    required double expandedWidth,
  }) {
    const double collapsedW = 40.0;
    final double expandedW = expandedWidth;
    const double capsuleH = 40.0;

    // Honor the exact OEM-reported [min..max] volume scale (e.g. 0..15 AOSP, 0..30,
    // or 0..150 HyperOS/MIUI/Samsung Sound Assistant — NEVER artificially cap at 30!).
    final minStep = _hwVolume.min;
    final maxStep = math.max(_hwVolume.max, minStep + 1);
    final currentStep = _hwVolume.current.clamp(minStep, maxStep);
    final ratio = ((currentStep - minStep) / (maxStep - minStep)).clamp(
      0.0,
      1.0,
    );
    final Color targetIconColor =
        (!expanded && _volumePressed && glass.buttonHighlightEnabled)
        ? glass.accentColor
        : glass.foregroundStrongColor;

    void handleDrag(double localDx, double liveWidth) {
      final denom = liveWidth > 1.0 ? liveWidth : expandedW;
      final nextRatio = (localDx / denom).clamp(0.0, 1.0);
      final nextLevel = (minStep + (nextRatio * (maxStep - minStep)).round())
          .clamp(minStep, maxStep);
      _lastLocalVolumeEditAt = DateTime.now();
      if (nextLevel != _hwVolume.current) {
        if ((maxStep - minStep) > 30) {
          WindChimeHaptics.tickThrottled();
        } else {
          WindChimeHaptics.tick();
        }
        setState(
          () => _hwVolume = HardwareVolumeSnapshot(
            min: minStep,
            current: nextLevel,
            max: maxStep,
            stepUnit: _hwVolume.stepUnit,
          ),
        );
        _enqueueVolumeWrite(nextLevel);
      }
    }

    return Listener(
      behavior: HitTestBehavior.opaque,
      onPointerDown: (_) {
        if (!expanded && !_volumePressed) {
          setState(() => _volumePressed = true);
        }
      },
      onPointerUp: (_) {
        if (_volumePressed) {
          setState(() => _volumePressed = false);
        }
      },
      onPointerCancel: (_) {
        if (_volumePressed) {
          setState(() => _volumePressed = false);
        }
      },
      child: AnimatedScale(
        scale: (!expanded && _volumePressed)
            ? WindChimeMotion.scaleButtonPress
            : 1.0,
        duration: _volumePressed
            ? const Duration(milliseconds: 110)
            : WindChimeMotion.standard,
        curve: _volumePressed ? Curves.easeOutCubic : WindChimeMotion.jelly,
        child: AnimatedContainer(
          duration: WindChimeMotion.standard,
          curve: WindChimeMotion.jelly,
          width: expanded ? expandedW : collapsedW,
          height: capsuleH,
          child: WindChimeGlassContainer(
            borderRadius: BorderRadius.circular(20),
            child: LayoutBuilder(
              builder: (context, constraints) {
                final liveW = constraints.maxWidth.isFinite
                    ? constraints.maxWidth
                    : (expanded ? expandedW : collapsedW);

                return GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: expanded
                      ? null
                      : () {
                          WindChimeHaptics.tap();
                          unawaited(_setVolumeExpanded(true));
                        },
                  onTapDown: expanded
                      ? (d) => handleDrag(d.localPosition.dx, liveW)
                      : null,
                  onHorizontalDragStart: expanded
                      ? (_) => setState(() => _volumeDragging = true)
                      : null,
                  onHorizontalDragUpdate: expanded
                      ? (d) => handleDrag(d.localPosition.dx, liveW)
                      : null,
                  onHorizontalDragEnd: expanded
                      ? (_) {
                          _lastLocalVolumeEditAt = DateTime.now();
                          setState(() => _volumeDragging = false);
                        }
                      : null,
                  onHorizontalDragCancel: expanded
                      ? () {
                          _lastLocalVolumeEditAt = DateTime.now();
                          setState(() => _volumeDragging = false);
                        }
                      : null,
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      // Layer 1: Volume fill bar + centered number strictly pinned to live capsule bounds
                      Positioned.fill(
                        child: AnimatedOpacity(
                          opacity: expanded ? 1.0 : 0.0,
                          duration: const Duration(milliseconds: 220),
                          curve: Curves.ease,
                          child: Stack(
                            fit: StackFit.expand,
                            children: [
                              Align(
                                alignment: Alignment.centerLeft,
                                child: AnimatedFractionallySizedBox(
                                  duration: _volumeDragging
                                      ? Duration.zero
                                      : const Duration(milliseconds: 100),
                                  curve: Curves.ease,
                                  widthFactor: ratio.clamp(0.0, 1.0),
                                  heightFactor: 1.0,
                                  child: DecoratedBox(
                                    decoration: BoxDecoration(
                                      color: glass.accentColor,
                                      borderRadius: BorderRadius.circular(20),
                                    ),
                                  ),
                                ),
                              ),
                              IgnorePointer(
                                child: Center(
                                  child: Text(
                                    '$currentStep',
                                    style: TextStyle(
                                      fontSize: 15,
                                      fontWeight: FontWeight.w700,
                                      color: glass.foregroundStrongColor,
                                      fontFeatures: const [
                                        FontFeature.tabularFigures(),
                                      ],
                                    ),
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),

                      // Layer 2: Speaker SVG smoothly slides right out of view on expand
                      AnimatedPositioned(
                        duration: WindChimeMotion.standard,
                        curve: Curves.ease,
                        top: 0,
                        bottom: 0,
                        right: expanded ? -collapsedW : 0.0,
                        width: collapsedW,
                        child: AnimatedOpacity(
                          opacity: expanded ? 0.0 : 1.0,
                          duration: const Duration(milliseconds: 180),
                          curve: Curves.ease,
                          child: Center(
                            child: TweenAnimationBuilder<Color?>(
                              tween: ColorTween(end: targetIconColor),
                              duration: WindChimeMotion.standard,
                              curve: Curves.ease,
                              builder: (_, color, _) => WindChimeIcon(
                                WindChimeIconData.volume,
                                size: 20,
                                color: color ?? targetIconColor,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                );
              },
            ),
          ),
        ),
      ),
    );
  }

  /// Exact `player_controller_button` 5-column proportion (`10% / 20% / 30% / 20% / 10%`
  /// summing to `90%` centered -> 5% outer margin on left & right, flush with Title & Progress Bar!).
  /// All 3 major circular buttons use strict `circularHitTest: true` so taps outside the circles
  /// NEVER fire!
  Widget _buildTransportRow({
    required WindChimeGlassTheme glass,
    required WindChimeL10n l10n,
    required bool hasTrack,
    required bool isPlaying,
    required PlayModeDto playMode,
    required bool isFavorite,
    required double rowWidth,
  }) {
    // Column widths inside the 90%-wide row correspond to original 10/20/30/20/10% of viewport:
    final prevNextSize = (rowWidth * (20.0 / 90.0) * 0.80).clamp(52.0, 72.0);
    final playSize = (rowWidth * (30.0 / 90.0) * 0.80).clamp(76.0, 104.0);
    final sideIconSize = (rowWidth * (10.0 / 90.0) * 0.80).clamp(24.0, 32.0);

    return SizedBox(
      width: rowWidth,
      child: Row(
        children: [
          // 10%: Play Mode (unframed, off-screen left fly-in like `play_method_button`)
          Expanded(
            flex: 10,
            child: Center(
              child: WindChimeTactileButton(
                minTouchSize: 44,
                pressedScale: WindChimeMotion.scaleIconPress,
                semanticLabel: l10n.playModeLabel(playMode),
                onTap: () => unawaited(_cyclePlayMode(playMode, l10n)),
                builder: (_, fg, _) => _PlayModeFlyCarousel(
                  activeMode: playMode,
                  size: sideIconSize,
                  color: fg,
                ),
              ),
            ),
          ),

          // 20%: Previous Track (exact circular hit-testing!)
          Expanded(
            flex: 20,
            child: Center(
              child: WindChimeTactileButton(
                useGlassContainer: true,
                width: prevNextSize,
                height: prevNextSize,
                circularHitTest: true,
                borderRadius: BorderRadius.circular(prevNextSize / 2),
                pressedScale: WindChimeMotion.scaleButtonPress,
                semanticLabel: l10n.prevTrack,
                onTap: () {
                  if (!hasTrack) return;
                  WindChimeHaptics.impact();
                  ref.read(playbackProvider.notifier).hintTrackSwitchDirection(-1);
                  unawaited(rust_pb.prevTrack());
                },
                builder: (_, fg, _) => WindChimeIcon(
                  WindChimeIconData.prev,
                  size: prevNextSize * 0.50,
                  color: fg,
                ),
              ),
            ),
          ),

          // 30%: Play / Pause (exact circular hit-testing + outer-circle-clipped 250% morph!)
          Expanded(
            flex: 30,
            child: Center(
              child: WindChimeTactileButton(
                useGlassContainer: true,
                width: playSize,
                height: playSize,
                circularHitTest: true,
                borderRadius: BorderRadius.circular(playSize / 2),
                pressedScale: WindChimeMotion.scaleButtonPress,
                semanticLabel: isPlaying ? l10n.pause : l10n.play,
                onTap: () {
                  // Strict no-op when no song is loaded (cover must NOT spin!)
                  if (!hasTrack) return;
                  WindChimeHaptics.impact();
                  unawaited(rust_pb.togglePlayPause());
                },
                builder: (_, fg, _) => WindChimePlayPauseMorphIcon(
                  isPlaying: isPlaying,
                  color: fg,
                  size: playSize * 0.50,
                ),
              ),
            ),
          ),

          // 20%: Next Track (exact circular hit-testing!)
          Expanded(
            flex: 20,
            child: Center(
              child: WindChimeTactileButton(
                useGlassContainer: true,
                width: prevNextSize,
                height: prevNextSize,
                circularHitTest: true,
                borderRadius: BorderRadius.circular(prevNextSize / 2),
                pressedScale: WindChimeMotion.scaleButtonPress,
                semanticLabel: l10n.nextTrack,
                onTap: () {
                  if (!hasTrack) return;
                  WindChimeHaptics.impact();
                  ref.read(playbackProvider.notifier).hintTrackSwitchDirection(1);
                  unawaited(rust_pb.nextTrack());
                },
                builder: (_, fg, _) => WindChimeIcon(
                  WindChimeIconData.next,
                  size: prevNextSize * 0.50,
                  color: fg,
                ),
              ),
            ),
          ),

          // 10%: Favorite Heart (unframed solid rounded heart + emotional bounce)
          Expanded(
            flex: 10,
            child: Center(
              child: WindChimeTactileButton(
                minTouchSize: 44,
                pressedScale: WindChimeMotion.scaleButtonPress,
                isActive: isFavorite,
                semanticLabel: isFavorite ? l10n.unlike : l10n.like,
                onTap: () {
                  if (!hasTrack) return;
                  unawaited(_toggleFavoriteWithBounce(isFavorite));
                },
                builder: (_, fg, _) => AnimatedScale(
                  scale: _heartScale,
                  duration: WindChimeMotion.fast,
                  curve: isFavorite ? Curves.ease : WindChimeMotion.jelly,
                  child: WindChimeIcon(
                    WindChimeIconData.heart,
                    size: sideIconSize,
                    color: isFavorite ? glass.accentColor : fg,
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Isolated 5Hz consumer for Page 1's bottom progress bar so 200ms ticks NEVER
/// rebuild the Vinyl Disc, Title pills, or Transport buttons!
class _PlayerProgressBarSlot extends ConsumerStatefulWidget {
  const _PlayerProgressBarSlot();

  @override
  ConsumerState<_PlayerProgressBarSlot> createState() =>
      _PlayerProgressBarSlotState();
}

class _PlayerProgressBarSlotState
    extends ConsumerState<_PlayerProgressBarSlot> {
  final GlobalKey _barKey = GlobalKey();

  @override
  Widget build(BuildContext context) {
    final pos = ref.watch(playbackPositionProvider);
    final fallbackDur = ref.watch(playbackProvider.select((s) => s.durationMs));
    final track = ref.watch(playbackProvider.select((s) => s.track));
    final isPlaying = ref.watch(playbackProvider.select((s) => s.isPlaying));
    final diag = ref.watch(
      engineBootstrapProvider.select((s) => s.diagnostics),
    );
    final route = ref.watch(audioOutputRouteProvider);
    final dragMode = ref.watch(
      uiPrefsProvider.select((s) => s.progressDragMode),
    );
    final showAudioInfo = ref.watch(
      uiPrefsProvider.select((s) => s.progressShowAudioInfo),
    );
    final l10n = ref.watch(windChimeL10nProvider);
    final dur = pos.durationMs > 0 ? pos.durationMs : fallbackDur;
    final brief = showAudioInfo
        ? formatProgressAudioBrief(
            track: track,
            diagnostics: diag,
            route: route,
            l10n: l10n,
          )
        : null;

    final morphedOut = ref.watch(
      shellNavigationProvider.select(
        (s) => s.renderedModal == ActiveModalKind.audioPipeline,
      ),
    );

    return IgnorePointer(
      ignoring: morphedOut,
      child: Opacity(
        opacity: morphedOut ? 0.0 : 1.0,
        child: WindChimeCapsuleProgressBar(
          key: _barKey,
          positionMs: pos.positionMs,
          durationMs: dur,
          height: 25.0,
          dragMode: dragMode,
          centerLabel: brief,
          animateChevrons: isPlaying && !morphedOut,
          onLongPress: () {
            WindChimeHaptics.heavy();
            Rect? originRect;
            final box = _barKey.currentContext?.findRenderObject() as RenderBox?;
            if (box != null && box.hasSize) {
              final raw = box.localToGlobal(Offset.zero) & box.size;
              originRect = Rect.fromCenter(
                center: raw.center,
                width: raw.width,
                height: 25.0,
              );
            }
            ref
                .read(shellNavigationProvider.notifier)
                .openModal(ActiveModalKind.audioPipeline, originRect: originRect);
          },
          onScrubStart: () =>
              ref.read(playbackPositionProvider.notifier).setScrubbing(true),
          onScrubUpdate: (ms) => ref
              .read(playbackPositionProvider.notifier)
              .setScrubbing(true, previewPositionMs: ms),
          onScrubCancel: () =>
              ref.read(playbackPositionProvider.notifier).setScrubbing(false),
          onSeekCommit: (ms) =>
              unawaited(ref.read(engineControllerProvider).seekAndSync(ms)),
        ),
      ),
    );
  }
}

/// Play-mode icon fly-in/fly-out carousel replicating `.play_method_button`:
///
/// - Renders ONLY the single active icon at rest (and during 100% of page switches),
///   making it mathematically impossible for the 4 mode icons to overlap or bleed
///   across `PageView` transitions.
/// - When the user cycles play mode, only the outgoing mode flies off the left edge
///   (`0 -> -25vw`) while the incoming mode springs in (`-25vw -> 0`) with `300ms jelly`.
class _PlayModeFlyCarousel extends StatefulWidget {
  const _PlayModeFlyCarousel({
    required this.activeMode,
    required this.size,
    required this.color,
  });

  final PlayModeDto activeMode;
  final double size;
  final Color color;

  @override
  State<_PlayModeFlyCarousel> createState() => _PlayModeFlyCarouselState();
}

class _PlayModeFlyCarouselState extends State<_PlayModeFlyCarousel>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  late PlayModeDto _currentMode;
  PlayModeDto? _exitingMode;

  static WindChimeIconData _iconFor(PlayModeDto mode) {
    return switch (mode) {
      PlayModeDto.singleLoop => WindChimeIconData.playSingleLoop,
      PlayModeDto.listLoop => WindChimeIconData.playLoop,
      PlayModeDto.sequential => WindChimeIconData.playOrder,
      PlayModeDto.shuffle => WindChimeIconData.playShuffle,
    };
  }

  @override
  void initState() {
    super.initState();
    _currentMode = widget.activeMode;
    _controller = AnimationController(
      vsync: this,
      duration: WindChimeMotion.standard,
      value: 1.0,
    )..addStatusListener((status) {
        if (status == AnimationStatus.completed &&
            _exitingMode != null &&
            mounted) {
          setState(() => _exitingMode = null);
        }
      });
  }

  @override
  void didUpdateWidget(covariant _PlayModeFlyCarousel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.activeMode != _currentMode) {
      _exitingMode = _currentMode;
      _currentMode = widget.activeMode;
      _controller.forward(from: 0.0);
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_exitingMode == null) {
      return SizedBox(
        width: widget.size,
        height: widget.size,
        child: WindChimeIcon(
          _iconFor(_currentMode),
          size: widget.size,
          color: widget.color,
        ),
      );
    }

    final offscreenDx = -(MediaQuery.sizeOf(context).width * 0.25).clamp(
      72.0,
      140.0,
    );
    return SizedBox(
      width: widget.size,
      height: widget.size,
      child: AnimatedBuilder(
        animation: _controller,
        builder: (context, _) {
          final t = WindChimeMotion.jelly.transform(_controller.value);
          final exiting = _exitingMode;
          return Stack(
            clipBehavior: Clip.none,
            children: [
              if (exiting != null)
                Transform.translate(
                  offset: Offset(t * offscreenDx, 0.0),
                  child: WindChimeIcon(
                    _iconFor(exiting),
                    size: widget.size,
                    color: widget.color,
                  ),
                ),
              Transform.translate(
                offset: Offset((1.0 - t) * offscreenDx, 0.0),
                child: WindChimeIcon(
                  _iconFor(_currentMode),
                  size: widget.size,
                  color: widget.color,
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

/// Adaptive width metrics for the Player's Title, Artist, and Volume controls.
@immutable
class PlayerHeaderLayout {
  const PlayerHeaderLayout({
    required this.titleMaxWidth,
    required this.artistMaxWidth,
    required this.volumeExpandedWidth,
  });

  final double titleMaxWidth;
  final double artistMaxWidth;
  final double volumeExpandedWidth;
}

/// Solves adaptive widths for Title, Artist, and Volume Capsule from screen width
/// (`contentWidth`) and measured pill text widths (`naturalTitlePillWidth`,
/// `naturalArtistPillWidth`), ensuring:
/// - **Zero overlap** between Artist and expanded Volume across narrow phones (`280dp`+),
///   standard phones (`350dp`), and tablets (`520dp`), including `jelly` overshoot headroom (`16px`).
/// - **Bounded ergonomics**: never cramped below usable slider width on narrow phones and
///   never stretched excessively wide on tablets.
PlayerHeaderLayout computePlayerHeaderLayout({
  required double contentWidth,
  required double naturalTitlePillWidth,
  required double naturalArtistPillWidth,
  required bool volumeExpanded,
}) {
  const double sleepReserved = 50.0; // 40px sleep button + 10px gap
  const double volumeCollapsedW = 40.0;
  const double collapsedGap = 12.0;
  const double expandedGap = 16.0; // Leaves >=6px air even at peak jelly overshoot

  // 1. Title cap (sits on row 0..40, cleanly 5px above Volume/Sleep 45..85):
  //    Short/medium titles hug fit-content naturally; long titles cap between
  //    [190, 320] (<= contentWidth) so narrow phones aren't cramped and tablets
  //    never stretch excessively wide.
  final double titleMaxWidth = math.min(
    contentWidth,
    (contentWidth * 0.78).clamp(190.0, 320.0),
  );

  // 2. Row 2 budget shared between Artist + gap + Volume (left of 50px Sleep button).
  final double row2Budget = math.max(140.0, contentWidth - sleepReserved);
  final double usableExpanded = math.max(100.0, row2Budget - expandedGap);

  // Volume expanded bounds: usable floor on narrow phones, capped ceiling on tablets.
  final double volMinW = math.min(
    usableExpanded * 0.50,
    (contentWidth * 0.32).clamp(100.0, 118.0),
  );
  final double volPreferredW = (contentWidth * 0.42).clamp(112.0, 170.0);
  const double volMaxW = 180.0;

  // Artist bounds: cap on wide/tablet displays so pill stays visually balanced.
  final double collapsedArtistMax = math
      .min(row2Budget - volumeCollapsedW - collapsedGap, 260.0)
      .clamp(72.0, 260.0);
  const double expandedArtistCap = 240.0;
  final double artistDesired = naturalArtistPillWidth.clamp(
    48.0,
    expandedArtistCap,
  );

  // Adaptive Volume width negotiation:
  // - When Artist is short/medium and leaves extra room, Volume grows comfortably up to `volMaxW`.
  // - When Artist is long and would collide, Volume gracefully yields down to `volMinW` so
  //   long artist names stay as readable as possible, then Artist caps at `usableExpanded - volW`.
  final double remainingForVol = usableExpanded - artistDesired;
  final double volumeExpandedWidth;
  if (remainingForVol >= volPreferredW) {
    volumeExpandedWidth = math
        .min(volMaxW, math.min(remainingForVol, volPreferredW + 16.0))
        .clamp(volMinW, volMaxW);
  } else {
    volumeExpandedWidth = remainingForVol.clamp(volMinW, volPreferredW);
  }

  final double expandedArtistMax = math
      .min(usableExpanded - volumeExpandedWidth, expandedArtistCap)
      .clamp(48.0, collapsedArtistMax);

  return PlayerHeaderLayout(
    titleMaxWidth: titleMaxWidth,
    artistMaxWidth: volumeExpanded ? expandedArtistMax : collapsedArtistMax,
    volumeExpandedWidth: volumeExpandedWidth,
  );
}

double _measureSingleLineWidth({
  required String text,
  required TextStyle style,
  required TextScaler textScaler,
  required TextDirection textDirection,
}) {
  final painter = TextPainter(
    text: TextSpan(text: text, style: style),
    maxLines: 1,
    textDirection: textDirection,
    textScaler: textScaler,
  )..layout();
  final width = painter.width;
  painter.dispose();
  return width;
}
