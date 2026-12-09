import 'dart:async';
import 'dart:ui';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:windchime/app/shell/navigation_state.dart';
import 'package:windchime/app/state/windchime_state.dart';
import 'package:windchime/app/theme/windchime_glass_theme.dart';
import 'package:windchime/app/theme/windchime_motion.dart';
import 'package:windchime/app/widgets/capsule_progress_bar.dart';
import 'package:windchime/app/widgets/glass_container.dart';
import 'package:windchime/app/widgets/liquid_lens_shader.dart';
import 'package:windchime/app/widgets/marquee_text.dart';
import 'package:windchime/app/widgets/tactile_glass_button.dart';
import 'package:windchime/features/player/play_pause_morph_icon.dart';
import 'package:windchime/features/player/vinyl_cover_disc.dart';
import 'package:windchime/src/rust/api/commands/playback.dart' as rust_pb;

/// 3-State Floating Liquid Glass Taskbar (doc/03 §1.2, §2.1, §2.2):
///
/// - `single` (50px): Page 1 Player — lower 4-icon nav row only.
/// - `doubleLayer` (105px): Page 0/2/3 — 50px Mini Player + 5px gap + 50px Nav bar.
/// - `hidden`: Slid below viewport; the Material B convex water-drop lens trails by `50ms`.
///
/// Gestures (exact thresholds from doc/03 & AGENTS.md Red Line #6):
/// - Nav bar: `touchstart` immediate absolute-snap to nearest tab + 100ms hold `1.25x` lens
///   expansion + `HapticFeedback.selectionClick()` on each tab boundary crossing (fixes B1!).
/// - Mini Player 3-in-1 compound gesture:
///   1. Tap (`|dx| <= 10px` & `< 500ms`) -> jump to Page 1 Player.
///   2. Horizontal drag (`|dx| > 10px`, clamped `±150px`): release `|dx| >= 50px` triggers
///      conveyor-belt track switch (`next`/`prev`) + `HapticFeedback.lightImpact()`.
///   3. Hold `500ms` without moving -> haptic confirmation + fullscreen `blur(10px)` scrub
///      overlay with relative damped mapping (`400px = 100%` duration), committing seek on up!
class WindChimeFloatingTaskbar extends ConsumerStatefulWidget {
  const WindChimeFloatingTaskbar({
    super.key,
    required this.onSelectPage,
  });

  final ValueChanged<int> onSelectPage;

  @override
  ConsumerState<WindChimeFloatingTaskbar> createState() =>
      _WindChimeFloatingTaskbarState();
}

class _WindChimeFloatingTaskbarState
    extends ConsumerState<WindChimeFloatingTaskbar> {
  // Bottom nav bar touchstart / drag lens state
  bool _navPressed = false;
  bool _lensFocused = false;
  Timer? _lensFocusTimer;
  int? _lastSnappedNavIndex;

  // 50ms delayed hidden state for the convex water-drop lens trail (doc/03 §1.2)
  bool _lensHiddenDelayed = false;
  Timer? _lensDelayTimer;

  // Mini Player 3-in-1 compound gesture state (doc/03 §2.2)
  bool _miniPressed = false;
  bool _miniDraggingSong = false;
  bool _miniFullscreenScrub = false;
  double _miniDragDx = 0.0;
  double _miniStartGlobalX = 0.0;
  int _scrubStartMs = 0;
  int _scrubPreviewMs = 0;
  Timer? _miniLongPressTimer;
  double _conveyorOffsetX = 0.0;
  bool _conveyorAnimating = false;

  static const List<IconData> _navIcons = [
    Icons.queue_music_rounded,
    Icons.album_rounded,
    Icons.library_music_rounded,
    Icons.tune_rounded,
  ];

  static const List<String> _navLabels = ['队列', '播放', '曲库', '设置'];

  @override
  void dispose() {
    _lensFocusTimer?.cancel();
    _lensDelayTimer?.cancel();
    _miniLongPressTimer?.cancel();
    super.dispose();
  }

  void _syncLensHiddenDelay(bool shouldHide) {
    if (_lensHiddenDelayed == shouldHide && _lensDelayTimer == null) return;
    _lensDelayTimer?.cancel();
    _lensDelayTimer = Timer(WindChimeMotion.lensDelay, () {
      if (!mounted) return;
      setState(() => _lensHiddenDelayed = shouldHide);
    });
  }

  void _handleNavPointerDown(Offset localPos, double barWidth) {
    final targetIndex = _indexForLocalDx(localPos.dx, barWidth);
    setState(() {
      _navPressed = true;
      _lensFocused = false;
    });
    _lensFocusTimer?.cancel();
    _lensFocusTimer = Timer(const Duration(milliseconds: 100), () {
      if (!mounted || !_navPressed) return;
      HapticFeedback.selectionClick();
      setState(() => _lensFocused = true);
    });
    _snapToNavIndex(targetIndex, emitHaptic: false);
  }

  void _handleNavPointerMove(Offset localPos, double barWidth) {
    final targetIndex = _indexForLocalDx(localPos.dx, barWidth);
    _snapToNavIndex(targetIndex, emitHaptic: true);
  }

  void _handleNavPointerUp() {
    _lensFocusTimer?.cancel();
    setState(() {
      _navPressed = false;
      _lensFocused = false;
      _lastSnappedNavIndex = null;
    });
  }

  int _indexForLocalDx(double dx, double barWidth) {
    if (barWidth <= 0) return 1;
    final raw = (dx / (barWidth / 4.0)).floor();
    return raw.clamp(0, 3);
  }

  void _snapToNavIndex(int targetIndex, {required bool emitHaptic}) {
    final currentPage = ref.read(shellNavigationProvider).activePage;
    if (targetIndex == currentPage && targetIndex == _lastSnappedNavIndex) {
      return;
    }
    // Fixed legacy Bug B1 (`closestIndex !== page` always true): only trigger on true tab change!
    if (targetIndex != currentPage) {
      if (emitHaptic) {
        HapticFeedback.selectionClick();
      }
      widget.onSelectPage(targetIndex);
    }
    _lastSnappedNavIndex = targetIndex;
  }

  // -------------------------------------------------------------------------
  // Mini Player 3-in-1 Compound Gesture (doc/03 §2.2)
  // -------------------------------------------------------------------------

  void _onMiniPointerDown(PointerDownEvent event) {
    final pb = ref.read(playbackProvider);
    _miniStartGlobalX = event.position.dx;
    _scrubStartMs = pb.positionMs;
    _scrubPreviewMs = pb.positionMs;

    setState(() {
      _miniPressed = true;
      _miniDraggingSong = false;
      _miniFullscreenScrub = false;
      _miniDragDx = 0.0;
    });

    _miniLongPressTimer?.cancel();
    _miniLongPressTimer = Timer(const Duration(milliseconds: 500), () {
      if (!mounted || !_miniPressed || _miniDraggingSong) return;
      final latestPb = ref.read(playbackProvider);
      if (latestPb.durationMs <= 0) return;
      HapticFeedback.mediumImpact();
      _scrubStartMs = latestPb.positionMs;
      _scrubPreviewMs = latestPb.positionMs;
      ref
          .read(playbackProvider.notifier)
          .setScrubbing(true, previewPositionMs: _scrubPreviewMs);
      ref.read(shellNavigationProvider.notifier).setFullscreenScrubActive(true);
      setState(() => _miniFullscreenScrub = true);
    });
  }

  void _onMiniPointerMove(PointerMoveEvent event) {
    if (!_miniPressed) return;
    final dx = event.position.dx - _miniStartGlobalX;

    if (_miniFullscreenScrub) {
      // Damped relative mapping: 400px drag = 100% track duration (doc/03 §2.2)
      final dur = ref.read(playbackProvider).durationMs;
      if (dur > 0) {
        final deltaMs = (dx * (dur / 400.0)).round();
        final nextMs = (_scrubStartMs + deltaMs).clamp(0, dur);
        setState(() => _scrubPreviewMs = nextMs);
        ref
            .read(playbackProvider.notifier)
            .setScrubbing(true, previewPositionMs: nextMs);
      }
      return;
    }

    // 10px deadzone cancels 500ms long-press timer and enters conveyor track-drag
    if (!_miniDraggingSong && dx.abs() > 10.0) {
      _miniLongPressTimer?.cancel();
      _miniDraggingSong = true;
    }
    if (_miniDraggingSong) {
      setState(() {
        _miniDragDx = dx.clamp(-150.0, 150.0);
      });
    }
  }

  Future<void> _onMiniPointerUp(PointerUpEvent event) async {
    _miniLongPressTimer?.cancel();
    if (!_miniPressed) return;

    final wasFullscreenScrub = _miniFullscreenScrub;
    final wasDraggingSong = _miniDraggingSong;
    final dx = _miniDragDx;

    setState(() {
      _miniPressed = false;
      _miniDraggingSong = false;
      _miniFullscreenScrub = false;
      _miniDragDx = 0.0;
    });

    if (wasFullscreenScrub) {
      ref.read(shellNavigationProvider.notifier).setFullscreenScrubActive(false);
      await ref.read(engineControllerProvider).seekAndSync(_scrubPreviewMs);
      return;
    }

    if (wasDraggingSong) {
      if (dx.abs() >= 50.0) {
        // Trigger conveyor-belt exit/re-entry + track switch + haptic (B6)
        HapticFeedback.lightImpact();
        final goNext = dx < 0; // Swipe left -> next, swipe right -> prev
        await _runConveyorSwitch(goNext: goNext);
      }
      return;
    }

    // Short tap within 10px deadzone -> switch smoothly to Page 1 Player
    widget.onSelectPage(ShellPageIndex.player);
  }

  void _onMiniPointerCancel(PointerCancelEvent event) {
    _miniLongPressTimer?.cancel();
    if (_miniFullscreenScrub) {
      ref.read(shellNavigationProvider.notifier).setFullscreenScrubActive(false);
      ref.read(playbackProvider.notifier).setScrubbing(false);
    }
    setState(() {
      _miniPressed = false;
      _miniDraggingSong = false;
      _miniFullscreenScrub = false;
      _miniDragDx = 0.0;
    });
  }

  Future<void> _runConveyorSwitch({required bool goNext}) async {
    if (_conveyorAnimating) return;
    _conveyorAnimating = true;
    final exitDir = goNext ? -240.0 : 240.0;
    setState(() => _conveyorOffsetX = exitDir);
    await Future<void>.delayed(const Duration(milliseconds: 160));
    if (goNext) {
      unawaited(rust_pb.nextTrack());
    } else {
      unawaited(rust_pb.prevTrack());
    }
    if (!mounted) return;
    // Teleport to opposite side instantly, then spring back into center
    setState(() => _conveyorOffsetX = -exitDir);
    await Future<void>.delayed(const Duration(milliseconds: 24));
    if (!mounted) return;
    setState(() => _conveyorOffsetX = 0.0);
    await Future<void>.delayed(const Duration(milliseconds: 260));
    _conveyorAnimating = false;
  }

  @override
  Widget build(BuildContext context) {
    final nav = ref.watch(shellNavigationProvider);
    final pb = ref.watch(playbackProvider);
    final glass = WindChimeGlassTheme.of(context);
    final bottomInset = MediaQuery.paddingOf(context).bottom;
    final screenWidth = MediaQuery.sizeOf(context).width;
    final barWidth = (screenWidth * 0.90).clamp(280.0, 520.0);

    final mode = nav.taskbarMode;
    final isHidden = mode == TaskbarMode.hidden;
    final isDouble = mode == TaskbarMode.doubleLayer;
    _syncLensHiddenDelay(isHidden);

    final double containerHeight = isDouble ? 105.0 : 50.0;
    final double hiddenShiftY = isHidden ? 180.0 + bottomInset : 0.0;
    final double lensHiddenShiftY = _lensHiddenDelayed ? 180.0 + bottomInset : 0.0;

    final double progressRatio = pb.durationMs > 0
        ? (pb.positionMs / pb.durationMs).clamp(0.0, 1.0)
        : 0.0;

    return Stack(
      children: [
        // Fullscreen blur(10px) Damped Scrub Overlay triggered by 500ms Mini-bar long press
        if (_miniFullscreenScrub)
          Positioned.fill(
            child: IgnorePointer(
              child: BackdropFilter(
                filter: ImageFilter.blur(sigmaX: 10, sigmaY: 10),
                child: Container(
                  color: Colors.black.withValues(alpha: 0.24),
                  alignment: const Alignment(0, 0.34), // ~67% viewport height (doc/03 §2.2)
                  padding: const EdgeInsets.symmetric(horizontal: 28),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        '${formatDurationMs(_scrubPreviewMs)} / ${formatDurationMs(pb.durationMs)}',
                        style: TextStyle(
                          fontSize: 24,
                          fontWeight: FontWeight.w700,
                          color: glass.foregroundStrongColor,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                      const SizedBox(height: 16),
                      SizedBox(
                        width: barWidth,
                        child: WindChimeCapsuleProgressBar(
                          positionMs: _scrubPreviewMs,
                          durationMs: pb.durationMs,
                          height: 12,
                          showTimeLabels: false,
                          interactive: false,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),

        // Main floating Taskbar anchored 20px above bottom safe inset
        Positioned(
          left: 0,
          right: 0,
          bottom: 20.0 + bottomInset,
          child: Center(
            child: LayoutBuilder(
              builder: (context, boxConstraints) {
                final actualWidth = barWidth.clamp(
                  0.0,
                  boxConstraints.maxWidth.isFinite
                      ? boxConstraints.maxWidth
                      : barWidth,
                );
                final actualSlotWidth = actualWidth / 4.0;
                final actualLensLeft = nav.activePage * actualSlotWidth;

                return SizedBox(
                  width: actualWidth,
                  height: 105.0,
                  child: Stack(
                    clipBehavior: Clip.none,
                    alignment: Alignment.bottomCenter,
                    children: [
                      // Glass shell scaling cleanly between 50px (single) and 105px (double)
                      AnimatedSlide(
                        offset: Offset(0, hiddenShiftY / 105.0),
                        duration: WindChimeMotion.standard,
                        curve: WindChimeMotion.jelly,
                        child: AnimatedScale(
                          scale: (_navPressed || _miniPressed)
                              ? WindChimeMotion.scaleContainerPress
                              : 1.0,
                          duration: WindChimeMotion.fast,
                          curve: WindChimeMotion.snappyPress,
                          child: AnimatedContainer(
                            duration: WindChimeMotion.standard,
                            curve: WindChimeMotion.jelly,
                            width: actualWidth,
                            height: containerHeight,
                            child: WindChimeGlassContainer(
                              forceBackdropBlur: true,
                              backdropSigma: 14,
                              borderRadius: BorderRadius.circular(25),
                              surfaceTint: glass.isLightCover
                                  ? Colors.white.withValues(alpha: 0.24)
                                  : Colors.black.withValues(alpha: 0.20),
                              child: ClipRRect(
                                borderRadius: BorderRadius.circular(25),
                                child: Stack(
                                  children: [
                                    // Upper 50px Mini Player bar (visible in doubleLayer)
                                    AnimatedPositioned(
                                      duration: WindChimeMotion.standard,
                                      curve: WindChimeMotion.subtleOvershoot,
                                      top: isDouble ? 0 : -55,
                                      left: 0,
                                      right: 0,
                                      height: 50,
                                      child: _buildMiniPlayerRow(
                                        pb,
                                        glass,
                                        progressRatio,
                                      ),
                                    ),

                                    // Lower 50px 4-Icon Nav Row
                                    AnimatedPositioned(
                                      duration: WindChimeMotion.standard,
                                      curve: WindChimeMotion.subtleOvershoot,
                                      bottom: 0,
                                      left: 0,
                                      right: 0,
                                      height: 50,
                                      child: _buildNavIconRow(
                                        nav.activePage,
                                        glass,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),

                      // Material B 9-layer Convex Water-Drop Lens (delayed 50ms when hiding!)
                      AnimatedPositioned(
                        duration: WindChimeMotion.standard,
                        curve: WindChimeMotion.jelly,
                        left: actualLensLeft,
                        bottom: -lensHiddenShiftY,
                        width: actualSlotWidth,
                        height: 50,
                        child: IgnorePointer(
                          child: AnimatedScale(
                            scale: _lensFocused
                                ? WindChimeMotion.scaleLensFocus
                                : (_navPressed
                                      ? WindChimeMotion.scaleContainerPress
                                      : 1.0),
                            duration: WindChimeMotion.fast,
                            curve: WindChimeMotion.jelly,
                            child: WindChimeGlassContainer(
                              material: WindChimeGlassMaterial.lens,
                              forceBackdropBlur: _lensFocused,
                              backdropSigma: 4,
                              borderRadius: BorderRadius.circular(25),
                              surfaceTint: Colors.white.withValues(
                                alpha: _lensFocused ? 0.14 : 0.06,
                              ),
                              child: WindChimeLiquidLensShaderOverlay(
                                focused: _lensFocused,
                                borderRadius: BorderRadius.circular(25),
                              ),
                            ),
                          ),
                        ),
                      ),

                      // Top-most transparent 50px Navigation Gesture Hit Zone (above lens!)
                      if (!isHidden)
                        Positioned(
                          left: 0,
                          right: 0,
                          bottom: 0,
                          height: 50,
                          child: Listener(
                            behavior: HitTestBehavior.opaque,
                            onPointerDown: (e) => _handleNavPointerDown(
                              e.localPosition,
                              actualWidth,
                            ),
                            onPointerMove: (e) => _handleNavPointerMove(
                              e.localPosition,
                              actualWidth,
                            ),
                            onPointerUp: (_) => _handleNavPointerUp(),
                            onPointerCancel: (_) => _handleNavPointerUp(),
                            child: Row(
                              children: List.generate(4, (index) {
                                return Expanded(
                                  child: Semantics(
                                    button: true,
                                    label: _navLabels[index],
                                    selected: index == nav.activePage,
                                    child: const ColoredBox(
                                      color: Colors.transparent,
                                      child: SizedBox.expand(),
                                    ),
                                  ),
                                );
                              }),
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
      ],
    );
  }

  Widget _buildNavIconRow(int activePage, WindChimeGlassTheme glass) {
    return ExcludeSemantics(
      child: Row(
        children: List.generate(4, (index) {
          final selected = index == activePage;
          return Expanded(
            child: Center(
              child: Icon(
                _navIcons[index],
                size: 23,
                color: selected
                    ? glass.readableAccentColor
                    : glass.foregroundColor,
              ),
            ),
          );
        }),
      ),
    );
  }

  Widget _buildMiniPlayerRow(
    PlaybackViewState pb,
    WindChimeGlassTheme glass,
    double progressRatio,
  ) {
    final title = pb.track?.title ?? '铃音 · 暂未播放';
    final artist = pb.track?.artistDisplay ?? '轻点曲库开始聆听';

    return Stack(
      children: [
        // 2.5px thin progress line across top edge (hides during fullscreen scrub)
        AnimatedOpacity(
          opacity: _miniFullscreenScrub ? 0.0 : 1.0,
          duration: WindChimeMotion.fast,
          child: Align(
            alignment: Alignment.topLeft,
            child: FractionallySizedBox(
              widthFactor: progressRatio,
              child: Container(
                height: 2.5,
                decoration: BoxDecoration(
                  color: glass.accentColor.withValues(alpha: 0.9),
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ),
          ),
        ),
        Row(
          children: [
            // Left compound-gesture zone (avoids right 50px play/pause button!)
            Expanded(
              child: Listener(
                behavior: HitTestBehavior.opaque,
                onPointerDown: _onMiniPointerDown,
                onPointerMove: _onMiniPointerMove,
                onPointerUp: _onMiniPointerUp,
                onPointerCancel: _onMiniPointerCancel,
                child: Padding(
                  padding: const EdgeInsets.only(left: 8, right: 4),
                  child: Row(
                    children: [
                      WindChimeVinylDisc(
                        coverPath: pb.activeThumbCoverPath,
                        size: 36,
                        isPlaying: pb.isPlaying,
                        restingRadiusFraction: 0.25,
                        showShadow: false,
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: ClipRect(
                          child: AnimatedContainer(
                            duration: _miniDraggingSong
                                ? Duration.zero
                                : const Duration(milliseconds: 220),
                            curve: WindChimeMotion.jelly,
                            transform: Matrix4.translationValues(
                              _miniDraggingSong ? _miniDragDx : _conveyorOffsetX,
                              0,
                              0,
                            ),
                            child: Column(
                              mainAxisAlignment: MainAxisAlignment.center,
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                WindChimeMarqueeText(
                                  text: title,
                                  style: TextStyle(
                                    fontSize: 13,
                                    fontWeight: FontWeight.w700,
                                    color: glass.foregroundStrongColor,
                                    height: 1.15,
                                  ),
                                ),
                                const SizedBox(height: 1),
                                Text(
                                  artist,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 10.5,
                                    color: glass.foregroundMutedColor,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            // Right isolated 50px Play / Pause button
            SizedBox(
              width: 50,
              height: 50,
              child: WindChimeTactileButton(
                onTap: () => unawaited(rust_pb.togglePlayPause()),
                pressedScale: WindChimeMotion.scaleIconPress,
                semanticLabel: pb.isPlaying ? '暂停' : '播放',
                builder: (_, fg, _) => WindChimePlayPauseMorphIcon(
                  isPlaying: pb.isPlaying,
                  color: fg,
                  size: 24,
                ),
              ),
            ),
          ],
        ),
      ],
    );
  }
}
