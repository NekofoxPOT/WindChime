import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:windchime/app/platform/platform_bridge.dart';
import 'package:windchime/app/shell/navigation_state.dart';
import 'package:windchime/app/state/windchime_state.dart';
import 'package:windchime/app/theme/windchime_glass_theme.dart';
import 'package:windchime/app/theme/windchime_motion.dart';
import 'package:windchime/app/widgets/capsule_progress_bar.dart';
import 'package:windchime/app/widgets/feather_mask.dart';
import 'package:windchime/app/widgets/glass_container.dart';
import 'package:windchime/app/widgets/marquee_text.dart';
import 'package:windchime/app/widgets/tactile_glass_button.dart';
import 'package:windchime/app/widgets/windchime_icons.dart';
import 'package:windchime/features/player/play_pause_morph_icon.dart';
import 'package:windchime/features/player/vinyl_cover_disc.dart';
import 'package:windchime/src/rust/api/commands/playback.dart' as rust_pb;
import 'package:windchime/src/rust/api/dto.dart';

/// Page 1: Flagship Liquid Glass Now-Playing Screen reproducing the exact 50% / 50%
/// layout, original SVG iconography, and jelly motion physics of `glass_ui/player/`.
class WindChimePlayerPage extends ConsumerStatefulWidget {
  const WindChimePlayerPage({super.key});

  @override
  ConsumerState<WindChimePlayerPage> createState() =>
      _WindChimePlayerPageState();
}

class _WindChimePlayerPageState extends ConsumerState<WindChimePlayerPage> {
  HardwareVolumeSnapshot _hwVolume = const HardwareVolumeSnapshot(
    current: 8,
    max: 15,
  );
  StreamSubscription<HardwareVolumeSnapshot>? _hwVolSub;
  double _heartScale = 1.0;

  @override
  void initState() {
    super.initState();
    _hwVolSub = WindChimePlatformBridge.instance.hardwareVolumeChanges.listen((
      snap,
    ) {
      if (!mounted) return;
      HapticFeedback.selectionClick();
      setState(() => _hwVolume = snap);
    });
  }

  @override
  void dispose() {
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

  Future<void> _cyclePlayMode(PlayModeDto current) async {
    HapticFeedback.selectionClick();
    final next = switch (current) {
      PlayModeDto.listLoop => PlayModeDto.singleLoop,
      PlayModeDto.singleLoop => PlayModeDto.shuffle,
      PlayModeDto.shuffle => PlayModeDto.sequential,
      PlayModeDto.sequential => PlayModeDto.listLoop,
    };
    await rust_pb.setPlayMode(mode: next);
  }

  Future<void> _toggleFavoriteWithBounce(bool currentlyFavorite) async {
    // Heart emotional bounce: like 1.0 -> 1.2 -> 1.0; unlike 1.0 -> 0.8 -> 1.0 (doc/02 §3.2)
    setState(() => _heartScale = currentlyFavorite ? 0.80 : 1.22);
    unawaited(ref.read(engineControllerProvider).toggleCurrentFavorite());
    await Future<void>.delayed(const Duration(milliseconds: 170));
    if (mounted) {
      setState(() => _heartScale = 1.0);
    }
  }

  @override
  Widget build(BuildContext context) {
    final pb = ref.watch(playbackProvider);
    final sleepTimer = ref.watch(sleepTimerProvider);
    final nav = ref.watch(shellNavigationProvider);
    final glass = WindChimeGlassTheme.of(context);

    final media = MediaQuery.of(context);
    final topInset = media.padding.top;
    final bottomInset = media.padding.bottom;

    final track = pb.track;
    final title = track?.title ?? '铃音 WindChime';
    final artist = track?.artistDisplay ?? '前往曲库选择一首歌吧';

    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      onTap: () {
        // Fixed legacy Bug B4: ONLY dismiss volume when actually expanded!
        if (nav.volumeCapsuleExpanded) {
          unawaited(_setVolumeExpanded(false));
        }
      },
      child: Padding(
        padding: EdgeInsets.fromLTRB(
          0,
          topInset + 10,
          0,
          bottomInset + 84, // Clearance above 50px single-row taskbar
        ),
        child: LayoutBuilder(
          builder: (context, constraints) {
            final width = constraints.maxWidth;
            final height = constraints.maxHeight;
            final contentWidth = (width * 0.90).clamp(280.0, 520.0);
            final halfHeight = height * 0.50;
            // Exact CSS `player_meta_img_frame`: `min(100cqw, 100cqh, 90%)`
            final coverSize = math
                .min(width * 0.84, halfHeight * 0.90)
                .clamp(160.0, 380.0);

            return Column(
              children: [
                // ===========================================================
                // Upper 50%: Pure Large Album Cover / Vinyl Disc
                // ===========================================================
                SizedBox(
                  height: halfHeight,
                  width: width,
                  child: Center(
                    child: WindChimeVinylDisc(
                      coverPath: pb.activeMediumCoverPath,
                      size: coverSize,
                      isPlaying: pb.isPlaying,
                      restingRadiusFraction: 0.05,
                    ),
                  ),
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
                        height: 98,
                        child: _buildTitleAndToolsRow(
                          glass: glass,
                          contentWidth: contentWidth,
                          title: title,
                          artist: artist,
                          volumeExpanded: nav.volumeCapsuleExpanded,
                          sleepTimer: sleepTimer,
                        ),
                      ),

                      // 2. 5-Control Transport Row (`10% / 20% / 30% / 20% / 10%`)
                      Expanded(
                        child: _buildTransportRow(
                          glass: glass,
                          pb: pb,
                          totalWidth: width.clamp(280.0, 560.0),
                        ),
                      ),

                      // 3. Bottom Double-Capsule Progress Bar (`90%` width, `25px` height)
                      SizedBox(
                        width: contentWidth,
                        child: WindChimeCapsuleProgressBar(
                          positionMs: pb.positionMs,
                          durationMs: pb.durationMs,
                          height: 25.0,
                          onScrubStart: () => ref
                              .read(playbackProvider.notifier)
                              .setScrubbing(true),
                          onScrubUpdate: (ms) => ref
                              .read(playbackProvider.notifier)
                              .setScrubbing(true, previewPositionMs: ms),
                          onSeekCommit: (ms) => unawaited(
                            ref.read(engineControllerProvider).seekAndSync(ms),
                          ),
                        ),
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

  /// Exact `player_controller_title` layout (`title.css`, `vol_control.css`, `sleep_timer.css`):
  /// Left stacked fit-content borderless-glow title & subtitle; right-aligned volume morph
  /// capsule (expands leftward `40px -> 150px`) and circular sleep timer button.
  Widget _buildTitleAndToolsRow({
    required WindChimeGlassTheme glass,
    required double contentWidth,
    required String title,
    required String artist,
    required bool volumeExpanded,
    required SleepTimerViewState sleepTimer,
  }) {
    final maxTitleW = contentWidth * (volumeExpanded ? 0.42 : 0.56);
    final maxSubW = contentWidth * (volumeExpanded ? 0.40 : 0.52);

    return Stack(
      clipBehavior: Clip.none,
      children: [
        // Top-left compact fit-content Title capsule (tap -> Queue centered)
        Positioned(
          top: 4,
          left: 0,
          child: ConstrainedBox(
            constraints: BoxConstraints(maxWidth: maxTitleW),
            child: WindChimeTactileButton(
              useGlassContainer: true,
              material: WindChimeGlassMaterial.borderlessGlow,
              borderRadius: BorderRadius.circular(20),
              height: 40,
              minTouchSize: 40,
              padding: const EdgeInsets.symmetric(horizontal: 14),
              pressedScale: WindChimeMotion.scaleButtonPress,
              onTap: () => ref
                  .read(shellNavigationProvider.notifier)
                  .jumpToQueueCentered(),
              builder: (_, _, _) => WindChimeMarqueeText(
                text: title,
                featherPreset: WindChimeFeatherPreset.horizontal30,
                style: TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w700,
                  color: glass.foregroundStrongColor,
                ),
              ),
            ),
          ),
        ),

        // Below title: compact fit-content Artist capsule
        Positioned(
          top: 52,
          left: 0,
          child: ConstrainedBox(
            constraints: BoxConstraints(maxWidth: maxSubW),
            child: WindChimeTactileButton(
              useGlassContainer: true,
              material: WindChimeGlassMaterial.borderlessGlow,
              borderRadius: BorderRadius.circular(15),
              height: 30,
              minTouchSize: 36,
              padding: const EdgeInsets.symmetric(horizontal: 12),
              pressedScale: WindChimeMotion.scaleButtonPress,
              onTap: () => ref
                  .read(shellNavigationProvider.notifier)
                  .jumpToQueueCentered(),
              builder: (_, _, _) => WindChimeMarqueeText(
                text: artist,
                featherPreset: WindChimeFeatherPreset.horizontal30,
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                  color: glass.foregroundColor,
                ),
              ),
            ),
          ),
        ),

        // Right (offset 50px from right edge): Smooth Sliding Morph Volume Capsule
        Positioned(
          top: 42,
          right: 50,
          child: _buildMorphingVolumeCapsule(
            glass: glass,
            expanded: volumeExpanded,
          ),
        ),

        // Far-right (`right: 0`): Circular Sleep Timer Button (original stopwatch SVG)
        Positioned(
          top: 42,
          right: 0,
          child: WindChimeTactileButton(
            useGlassContainer: true,
            width: 40,
            height: 40,
            minTouchSize: 44,
            borderRadius: BorderRadius.circular(20),
            isActive: sleepTimer.active,
            pressedScale: WindChimeMotion.scaleButtonPress,
            semanticLabel: '睡眠定时',
            onTap: () => ref
                .read(shellNavigationProvider.notifier)
                .openModal(ActiveModalKind.sleepTimer),
            builder: (_, fg, _) => WindChimeIcon(
              WindChimeIconData.sleepTimer,
              size: 20,
              color: sleepTimer.active ? glass.accentColor : fg,
            ),
          ),
        ),
      ],
    );
  }

  /// True sliding-track volume morph reproducing `vol_control.css`:
  /// Outer capsule springs `40px -> 150px` leftward (`300ms jelly`) while the inner
  /// `[150px slider | 40px speaker]` rail slides smoothly `right: 0 -> right: -40px`
  /// (`300ms ease`) with zero flickering swap!
  Widget _buildMorphingVolumeCapsule({
    required WindChimeGlassTheme glass,
    required bool expanded,
  }) {
    const double collapsedW = 40.0;
    const double expandedW = 150.0;
    const double capsuleH = 40.0;

    final maxSteps = _hwVolume.max.clamp(1, 30);
    final currentStep = _hwVolume.current.clamp(0, maxSteps);
    final ratio = currentStep / maxSteps;

    void handleDrag(double localDx) {
      final nextRatio = (localDx / expandedW).clamp(0.0, 1.0);
      final nextLevel = (nextRatio * maxSteps).round();
      if (nextLevel != _hwVolume.current) {
        HapticFeedback.selectionClick();
        setState(
          () => _hwVolume = HardwareVolumeSnapshot(
            current: nextLevel,
            max: maxSteps,
          ),
        );
        unawaited(WindChimePlatformBridge.instance.setSystemVolume(nextLevel));
      }
    }

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: expanded ? null : () => unawaited(_setVolumeExpanded(true)),
      onTapDown: expanded ? (d) => handleDrag(d.localPosition.dx) : null,
      onHorizontalDragUpdate: expanded
          ? (d) => handleDrag(d.localPosition.dx)
          : null,
      child: AnimatedContainer(
        duration: WindChimeMotion.standard,
        curve: WindChimeMotion.jelly,
        width: expanded ? expandedW : collapsedW,
        height: capsuleH,
        child: WindChimeGlassContainer(
          borderRadius: BorderRadius.circular(20),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(20),
            child: Stack(
              children: [
                AnimatedPositioned(
                  duration: WindChimeMotion.standard,
                  curve: Curves.ease,
                  top: 0,
                  bottom: 0,
                  right: expanded ? -collapsedW : 0.0,
                  width: expandedW + collapsedW,
                  child: Row(
                    children: [
                      // Left 150px: Liquid accent fill + centered hardware step number
                      SizedBox(
                        width: expandedW,
                        height: capsuleH,
                        child: Stack(
                          fit: StackFit.expand,
                          children: [
                            AnimatedPositioned(
                              duration: const Duration(milliseconds: 110),
                              curve: WindChimeMotion.jelly,
                              top: 0,
                              bottom: 0,
                              left: (ratio * expandedW) - expandedW,
                              width: expandedW,
                              child: Container(
                                decoration: BoxDecoration(
                                  color: glass.accentColor,
                                  borderRadius: BorderRadius.circular(20),
                                ),
                              ),
                            ),
                            // IgnorePointer permanently fixes legacy Bug B2!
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
                      // Right 40px: Original speaker SVG icon
                      SizedBox(
                        width: collapsedW,
                        height: capsuleH,
                        child: Center(
                          child: WindChimeIcon(
                            WindChimeIconData.volume,
                            size: 20,
                            color: glass.foregroundColor,
                          ),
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
    );
  }

  /// Exact `player_controller_button` 5-column proportion (`10% / 20% / 30% / 20% / 10%`):
  /// Mode (unframed, off-screen left fly-in!) | Prev (circle glass) | Play/Pause (large circle glass)
  /// | Next (circle glass) | Favorite Heart (unframed solid rounded heart with bounce).
  Widget _buildTransportRow({
    required WindChimeGlassTheme glass,
    required PlaybackViewState pb,
    required double totalWidth,
  }) {
    final prevNextSize = (totalWidth * 0.16).clamp(52.0, 68.0);
    final playSize = (totalWidth * 0.24).clamp(74.0, 96.0);
    final sideIconSize = (totalWidth * 0.075).clamp(24.0, 32.0);

    return SizedBox(
      width: totalWidth,
      child: Row(
        children: [
          // 10%: Play Mode (unframed, off-screen horizontal fly-in like `play_method_button`)
          Expanded(
            flex: 10,
            child: Center(
              child: WindChimeTactileButton(
                minTouchSize: 48,
                pressedScale: WindChimeMotion.scaleIconPress,
                semanticLabel: _playModeLabel(pb.playMode),
                onTap: () => unawaited(_cyclePlayMode(pb.playMode)),
                builder: (_, fg, _) => _PlayModeFlyCarousel(
                  activeMode: pb.playMode,
                  size: sideIconSize,
                  color: fg,
                ),
              ),
            ),
          ),

          // 20%: Previous Track (circular glass)
          Expanded(
            flex: 20,
            child: Center(
              child: WindChimeTactileButton(
                useGlassContainer: true,
                width: prevNextSize,
                height: prevNextSize,
                borderRadius: BorderRadius.circular(prevNextSize / 2),
                pressedScale: WindChimeMotion.scaleButtonPress,
                semanticLabel: '上一首',
                onTap: () {
                  HapticFeedback.lightImpact();
                  unawaited(rust_pb.prevTrack());
                },
                builder: (_, fg, _) => WindChimeIcon(
                  WindChimeIconData.prev,
                  size: prevNextSize * 0.48,
                  color: fg,
                ),
              ),
            ),
          ),

          // 30%: Play / Pause (large circular glass + 250% sliding dual-icon morph)
          Expanded(
            flex: 30,
            child: Center(
              child: WindChimeTactileButton(
                useGlassContainer: true,
                width: playSize,
                height: playSize,
                borderRadius: BorderRadius.circular(playSize / 2),
                pressedScale: WindChimeMotion.scaleButtonPress,
                semanticLabel: pb.isPlaying ? '暂停' : '播放',
                onTap: () => unawaited(rust_pb.togglePlayPause()),
                builder: (_, fg, _) => WindChimePlayPauseMorphIcon(
                  isPlaying: pb.isPlaying,
                  color: fg,
                  size: playSize * 0.46,
                ),
              ),
            ),
          ),

          // 20%: Next Track (circular glass)
          Expanded(
            flex: 20,
            child: Center(
              child: WindChimeTactileButton(
                useGlassContainer: true,
                width: prevNextSize,
                height: prevNextSize,
                borderRadius: BorderRadius.circular(prevNextSize / 2),
                pressedScale: WindChimeMotion.scaleButtonPress,
                semanticLabel: '下一首',
                onTap: () {
                  HapticFeedback.lightImpact();
                  unawaited(rust_pb.nextTrack());
                },
                builder: (_, fg, _) => WindChimeIcon(
                  WindChimeIconData.next,
                  size: prevNextSize * 0.48,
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
                minTouchSize: 48,
                pressedScale: WindChimeMotion.scaleIconPress,
                isActive: pb.isFavorite,
                semanticLabel: pb.isFavorite ? '取消喜欢' : '喜欢',
                onTap: () => unawaited(_toggleFavoriteWithBounce(pb.isFavorite)),
                builder: (_, fg, _) => AnimatedScale(
                  scale: _heartScale,
                  duration: WindChimeMotion.fast,
                  curve: WindChimeMotion.jelly,
                  child: WindChimeIcon(
                    WindChimeIconData.heart,
                    size: sideIconSize,
                    color: pb.isFavorite ? glass.accentColor : fg,
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  String _playModeLabel(PlayModeDto mode) {
    return switch (mode) {
      PlayModeDto.listLoop => '列表循环',
      PlayModeDto.singleLoop => '单曲循环',
      PlayModeDto.shuffle => '随机播放',
      PlayModeDto.sequential => '顺序播放',
    };
  }
}

/// Unclipped 4-mode stack replicating `.play_method_button { left: 0 / -25vw }`
/// where inactive icons fly cleanly off the left screen edge and the active icon
/// springs back from the left with `300ms` jelly elastic overshoot!
class _PlayModeFlyCarousel extends StatelessWidget {
  const _PlayModeFlyCarousel({
    required this.activeMode,
    required this.size,
    required this.color,
  });

  final PlayModeDto activeMode;
  final double size;
  final Color color;

  static const _entries = [
    (PlayModeDto.singleLoop, WindChimeIconData.playSingleLoop),
    (PlayModeDto.listLoop, WindChimeIconData.playLoop),
    (PlayModeDto.sequential, WindChimeIconData.playOrder),
    (PlayModeDto.shuffle, WindChimeIconData.playShuffle),
  ];

  @override
  Widget build(BuildContext context) {
    final offscreenDx = -(MediaQuery.sizeOf(context).width * 0.25).clamp(
      72.0,
      140.0,
    );
    return SizedBox(
      width: size,
      height: size,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          for (final (mode, iconData) in _entries)
            AnimatedPositioned(
              duration: WindChimeMotion.standard,
              curve: WindChimeMotion.jelly,
              top: 0,
              left: mode == activeMode ? 0 : offscreenDx,
              child: AnimatedOpacity(
                duration: const Duration(milliseconds: 180),
                opacity: mode == activeMode ? 1.0 : 0.0,
                child: WindChimeIcon(iconData, size: size, color: color),
              ),
            ),
        ],
      ),
    );
  }
}
