import 'dart:async';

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
import 'package:windchime/features/player/play_pause_morph_icon.dart';
import 'package:windchime/features/player/vinyl_cover_disc.dart';
import 'package:windchime/src/rust/api/commands/playback.dart' as rust_pb;
import 'package:windchime/src/rust/api/dto.dart';

/// Page 1: Flagship Liquid Glass Now-Playing Screen (doc/02 & doc/03 §2.4).
class WindChimePlayerPage extends ConsumerStatefulWidget {
  const WindChimePlayerPage({super.key});

  @override
  ConsumerState<WindChimePlayerPage> createState() =>
      _WindChimePlayerPageState();
}

class _WindChimePlayerPageState extends ConsumerState<WindChimePlayerPage> {
  HardwareVolumeSnapshot _hwVolume = const HardwareVolumeSnapshot(
    current: 12,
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
    unawaited(WindChimePlatformBridge.instance.setHardwareVolumeObservation(false));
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
    final screenWidth = media.size.width;
    final screenHeight = media.size.height;

    final contentWidth = (screenWidth * 0.90).clamp(280.0, 520.0);
    final coverSize = (screenWidth * 0.72).clamp(200.0, screenHeight * 0.36);

    final track = pb.track;
    final title = track?.title ?? '铃音 WindChime';
    final artist = track?.artistDisplay ?? '前往曲库选择一首歌吧';
    final qualityBadge = track?.qualityBadge;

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
          topInset + 12,
          0,
          bottomInset + 86, // Clearance above 50px single-row taskbar
        ),
        child: Center(
          child: SizedBox(
            width: contentWidth,
            child: Column(
              children: [
                // Top Row: Sleep Timer (left) + Inline Expandable Volume Capsule (right)
                _buildTopControlRow(
                  glass: glass,
                  sleepTimer: sleepTimer,
                  volumeExpanded: nav.volumeCapsuleExpanded,
                  qualityBadge: qualityBadge,
                  track: track,
                ),

                // Upper half: Signature 360° Vinyl Album Disc
                Expanded(
                  flex: 11,
                  child: Center(
                    child: WindChimeVinylDisc(
                      coverPath: pb.activeMediumCoverPath,
                      size: coverSize,
                      isPlaying: pb.isPlaying,
                      restingRadiusFraction: 0.05,
                    ),
                  ),
                ),

                // Lower half: Borderless Inner-Glow Title/Artist + Transport + Double Capsule Bar
                Expanded(
                  flex: 9,
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                    children: [
                      // Borderless inner-glow Title & Artist capsules (tap -> Queue centered!)
                      Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          WindChimeTactileButton(
                            useGlassContainer: true,
                            material: WindChimeGlassMaterial.borderlessGlow,
                            borderRadius: BorderRadius.circular(22),
                            padding: const EdgeInsets.symmetric(
                              horizontal: 18,
                              vertical: 9,
                            ),
                            width: contentWidth,
                            pressedScale: WindChimeMotion.scaleButtonPress,
                            onTap: () => ref
                                .read(shellNavigationProvider.notifier)
                                .jumpToQueueCentered(),
                            builder: (_, _, _) => WindChimeMarqueeText(
                              text: title,
                              textAlign: TextAlign.center,
                              featherPreset:
                                  WindChimeFeatherPreset.horizontal30,
                              style: TextStyle(
                                fontSize: 18.5,
                                fontWeight: FontWeight.w700,
                                color: glass.foregroundStrongColor,
                              ),
                            ),
                          ),
                          const SizedBox(height: 8),
                          WindChimeTactileButton(
                            useGlassContainer: true,
                            material: WindChimeGlassMaterial.borderlessGlow,
                            borderRadius: BorderRadius.circular(18),
                            padding: const EdgeInsets.symmetric(
                              horizontal: 16,
                              vertical: 6,
                            ),
                            width: contentWidth * 0.78,
                            minTouchSize: 40,
                            pressedScale: WindChimeMotion.scaleButtonPress,
                            onTap: () => ref
                                .read(shellNavigationProvider.notifier)
                                .jumpToQueueCentered(),
                            builder: (_, _, _) => WindChimeMarqueeText(
                              text: artist,
                              textAlign: TextAlign.center,
                              featherPreset:
                                  WindChimeFeatherPreset.horizontal30,
                              style: TextStyle(
                                fontSize: 13.5,
                                fontWeight: FontWeight.w500,
                                color: glass.foregroundColor,
                              ),
                            ),
                          ),
                        ],
                      ),

                      // Symmetric Double-Capsule Progress Bar (doc/02 §3.3 #1)
                      WindChimeCapsuleProgressBar(
                        positionMs: pb.positionMs,
                        durationMs: pb.durationMs,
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

                      // 5-Control Transport Bar (Mode / Prev / Play-Pause / Next / Favorite)
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          // Play Mode with off-screen horizontal fly-in animation
                          WindChimeTactileButton(
                            useGlassContainer: true,
                            width: 48,
                            height: 48,
                            borderRadius: BorderRadius.circular(24),
                            pressedScale: WindChimeMotion.scaleIconPress,
                            semanticLabel: _playModeLabel(pb.playMode),
                            onTap: () => unawaited(_cyclePlayMode(pb.playMode)),
                            builder: (_, fg, _) => AnimatedSwitcher(
                              duration: WindChimeMotion.medium,
                              transitionBuilder: (child, anim) =>
                                  SlideTransition(
                                    position: Tween<Offset>(
                                      begin: const Offset(-1.2, 0),
                                      end: Offset.zero,
                                    ).animate(
                                      CurvedAnimation(
                                        parent: anim,
                                        curve: WindChimeMotion.jelly,
                                      ),
                                    ),
                                    child: FadeTransition(
                                      opacity: anim,
                                      child: child,
                                    ),
                                  ),
                              child: Icon(
                                _playModeIcon(pb.playMode),
                                key: ValueKey<PlayModeDto>(pb.playMode),
                                size: 22,
                                color: fg,
                              ),
                            ),
                          ),

                          // Previous Track
                          WindChimeTactileButton(
                            useGlassContainer: true,
                            width: 52,
                            height: 52,
                            borderRadius: BorderRadius.circular(26),
                            pressedScale: WindChimeMotion.scaleButtonPress,
                            semanticLabel: '上一首',
                            onTap: () {
                              HapticFeedback.lightImpact();
                              unawaited(rust_pb.prevTrack());
                            },
                            builder: (_, fg, _) => Icon(
                              Icons.skip_previous_rounded,
                              size: 28,
                              color: fg,
                            ),
                          ),

                          // Center Play / Pause Morph Button (+2.5% optical centroid shift)
                          WindChimeTactileButton(
                            useGlassContainer: true,
                            width: 66,
                            height: 66,
                            borderRadius: BorderRadius.circular(33),
                            pressedScale: WindChimeMotion.scaleButtonPress,
                            semanticLabel: pb.isPlaying ? '暂停' : '播放',
                            onTap: () => unawaited(rust_pb.togglePlayPause()),
                            builder: (_, fg, _) => WindChimePlayPauseMorphIcon(
                              isPlaying: pb.isPlaying,
                              color: fg,
                              size: 34,
                            ),
                          ),

                          // Next Track
                          WindChimeTactileButton(
                            useGlassContainer: true,
                            width: 52,
                            height: 52,
                            borderRadius: BorderRadius.circular(26),
                            pressedScale: WindChimeMotion.scaleButtonPress,
                            semanticLabel: '下一首',
                            onTap: () {
                              HapticFeedback.lightImpact();
                              unawaited(rust_pb.nextTrack());
                            },
                            builder: (_, fg, _) => Icon(
                              Icons.skip_next_rounded,
                              size: 28,
                              color: fg,
                            ),
                          ),

                          // Favorite Heart with emotional 1.2x / 0.8x spring bounce
                          WindChimeTactileButton(
                            useGlassContainer: true,
                            width: 48,
                            height: 48,
                            borderRadius: BorderRadius.circular(24),
                            pressedScale: WindChimeMotion.scaleIconPress,
                            isActive: pb.isFavorite,
                            semanticLabel: pb.isFavorite ? '取消喜欢' : '喜欢',
                            onTap: () => unawaited(
                              _toggleFavoriteWithBounce(pb.isFavorite),
                            ),
                            builder: (_, fg, _) => AnimatedScale(
                              scale: _heartScale,
                              duration: WindChimeMotion.fast,
                              curve: WindChimeMotion.jelly,
                              child: Icon(
                                pb.isFavorite
                                    ? Icons.favorite_rounded
                                    : Icons.favorite_border_rounded,
                                size: 22,
                                color: pb.isFavorite ? glass.accentColor : fg,
                              ),
                            ),
                          ),
                        ],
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

  Widget _buildTopControlRow({
    required WindChimeGlassTheme glass,
    required SleepTimerViewState sleepTimer,
    required bool volumeExpanded,
    required QualityBadgeDto? qualityBadge,
    required TrackDetailDto? track,
  }) {
    final String? qualityPill = switch (qualityBadge) {
      QualityBadgeDto.dsd =>
        track != null && track.sampleRateHz >= 5_600_000 ? 'DSD128+' : 'DSD',
      QualityBadgeDto.hiRes => 'Hi-Res',
      _ => null,
    };

    return SizedBox(
      height: 48,
      child: Row(
        children: [
          // Sleep Timer button — stays permanently accented while running (fixes Bug B4!)
          WindChimeTactileButton(
            useGlassContainer: true,
            width: sleepTimer.active ? 92 : 42,
            height: 42,
            borderRadius: BorderRadius.circular(21),
            isActive: sleepTimer.active,
            pressedScale: WindChimeMotion.scaleButtonPress,
            semanticLabel: '睡眠定时',
            onTap: () => ref
                .read(shellNavigationProvider.notifier)
                .openModal(ActiveModalKind.sleepTimer),
            builder: (_, fg, _) => Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  Icons.bedtime_rounded,
                  size: 19,
                  color: sleepTimer.active ? glass.accentColor : fg,
                ),
                if (sleepTimer.active) ...[
                  const SizedBox(width: 4),
                  Text(
                    formatDurationMs(sleepTimer.remainingSec * 1000),
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                      color: glass.accentColor,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ],
              ],
            ),
          ),

          const Spacer(),

          if (qualityPill != null && !volumeExpanded)
            WindChimeGlassContainer(
              height: 28,
              borderRadius: BorderRadius.circular(14),
              padding: const EdgeInsets.symmetric(horizontal: 10),
              alignment: Alignment.center,
              child: Text(
                qualityPill,
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w700,
                  color: glass.readableAccentColor,
                  letterSpacing: 0.6,
                ),
              ),
            ),

          const Spacer(),

          // Inline Expandable Volume Capsule (42px -> 156px, fixes Bug B2 with IgnorePointer text!)
          _buildVolumeCapsule(glass: glass, expanded: volumeExpanded),
        ],
      ),
    );
  }

  Widget _buildVolumeCapsule({
    required WindChimeGlassTheme glass,
    required bool expanded,
  }) {
    final maxSteps = _hwVolume.max.clamp(1, 30);
    final currentStep = _hwVolume.current.clamp(0, maxSteps);
    final ratio = currentStep / maxSteps;

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: expanded ? null : () => unawaited(_setVolumeExpanded(true)),
      onHorizontalDragUpdate: expanded
          ? (details) {
              const capsuleW = 156.0;
              final nextRatio = (details.localPosition.dx / capsuleW).clamp(
                0.0,
                1.0,
              );
              final nextLevel = (nextRatio * maxSteps).round();
              if (nextLevel != _hwVolume.current) {
                HapticFeedback.selectionClick();
                setState(
                  () => _hwVolume = HardwareVolumeSnapshot(
                    current: nextLevel,
                    max: maxSteps,
                  ),
                );
                unawaited(
                  WindChimePlatformBridge.instance.setSystemVolume(nextLevel),
                );
              }
            }
          : null,
      child: AnimatedContainer(
        duration: WindChimeMotion.standard,
        curve: WindChimeMotion.jelly,
        width: expanded ? 156.0 : 42.0,
        height: 42.0,
        child: WindChimeGlassContainer(
          borderRadius: BorderRadius.circular(21),
          child: expanded
              ? Stack(
                  fit: StackFit.expand,
                  children: [
                    FractionallySizedBox(
                      alignment: Alignment.centerLeft,
                      widthFactor: ratio,
                      child: Container(
                        decoration: BoxDecoration(
                          color: glass.accentColor.withValues(alpha: 0.55),
                          borderRadius: BorderRadius.circular(21),
                        ),
                      ),
                    ),
                    // IgnorePointer permanently fixes legacy Bug B2 where #vol_value blocked dragging!
                    IgnorePointer(
                      child: Center(
                        child: Text(
                          '$currentStep',
                          style: TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.w700,
                            color: glass.foregroundStrongColor,
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                        ),
                      ),
                    ),
                  ],
                )
              : Center(
                  child: Icon(
                    currentStep == 0
                        ? Icons.volume_off_rounded
                        : Icons.volume_up_rounded,
                    size: 20,
                    color: glass.foregroundStrongColor,
                  ),
                ),
        ),
      ),
    );
  }

  IconData _playModeIcon(PlayModeDto mode) {
    return switch (mode) {
      PlayModeDto.listLoop => Icons.repeat_rounded,
      PlayModeDto.singleLoop => Icons.repeat_one_rounded,
      PlayModeDto.shuffle => Icons.shuffle_rounded,
      PlayModeDto.sequential => Icons.trending_flat_rounded,
    };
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
