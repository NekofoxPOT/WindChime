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
import 'package:windchime/app/widgets/windchime_icons.dart';
import 'package:windchime/features/player/play_pause_morph_icon.dart';
import 'package:windchime/features/player/vinyl_cover_disc.dart';
import 'package:windchime/src/rust/api/commands/playback.dart' as rust_pb;

/// 3-State Floating Liquid Glass Taskbar reproducing `taskbar.css`, `musicbar.css`,
/// and `bg_song_range.css`:
///
/// - `single` (50px): Page 1 Player — lower 4-icon nav row only.
/// - `doubleLayer` (105px): Page 0/2/3 — 50px Mini Player + 5px gap + 50px Nav bar.
/// - `hidden`: Slid below viewport; Material B water-drop lens trails by exact `50ms`.
/// - Uses original `glass_ui` SVG icons (`queue / play / folder / settingsGear`) with
///   pure Sakura Pink active fill (`300ms ease`).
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

  // 50ms delayed hidden state for the convex water-drop lens trail (`taskbar/js/function.js:93,100`)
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
  bool _conveyorInstantJump = false;

  static const List<WindChimeIconData> _navIcons = [
    WindChimeIconData.queue,
    WindChimeIconData.play,
    WindChimeIconData.folder,
    WindChimeIconData.settingsGear,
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
      _lensDelayTimer = null;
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
    setState(() {
      _conveyorInstantJump = false;
      _conveyorOffsetX = exitDir;
    });
    await Future<void>.delayed(const Duration(milliseconds: 170));
    if (goNext) {
      unawaited(rust_pb.nextTrack());
    } else {
      unawaited(rust_pb.prevTrack());
    }
    if (!mounted) return;
    // Instant teleport to opposite side (zero transition) before springing back to center!
    setState(() {
      _conveyorInstantJump = true;
      _conveyorOffsetX = -exitDir;
    });
    await Future<void>.delayed(const Duration(milliseconds: 24));
    if (!mounted) return;
    setState(() {
      _conveyorInstantJump = false;
      _conveyorOffsetX = 0.0;
    });
    await Future<void>.delayed(const Duration(milliseconds: 300));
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
    final double hiddenShiftY = isHidden ? 150.0 + bottomInset : 0.0;
    final double lensHiddenShiftY = _lensHiddenDelayed
        ? 150.0 + bottomInset
        : 0.0;

    final double progressRatio = pb.durationMs > 0
        ? (pb.positionMs / pb.durationMs).clamp(0.0, 1.0)
        : 0.0;

    return Stack(
      children: [
        // Smooth Fade-in/out Fullscreen blur(10px) Damped Scrub Overlay (`bg_song_range.css`)
        Positioned.fill(
          child: IgnorePointer(
            ignoring: true,
            child: AnimatedOpacity(
              opacity: _miniFullscreenScrub ? 1.0 : 0.0,
              duration: WindChimeMotion.standard,
              curve: Curves.ease,
              child: _miniFullscreenScrub
                  ? BackdropFilter(
                      filter: ImageFilter.blur(sigmaX: 10, sigmaY: 10),
                      child: Container(
                        color: Colors.transparent,
                        alignment: const Alignment(0, 0.34), // ~67% viewport height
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
                                fontFeatures: const [
                                  FontFeature.tabularFigures(),
                                ],
                              ),
                            ),
                            const SizedBox(height: 16),
                            SizedBox(
                              width: barWidth,
                              child: WindChimeCapsuleProgressBar(
                                positionMs: _scrubPreviewMs,
                                durationMs: pb.durationMs,
                                height: 10,
                                showTimeLabels: false,
                                interactive: false,
                              ),
                            ),
                          ],
                        ),
                      ),
                    )
                  : const SizedBox.shrink(),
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
                // Match CSS `taskbar_page_screen`: width ~25% centered on each evenly-spaced icon
                final slotWidth = actualWidth / 4.0;
                final lensWidth = (actualWidth * 0.275).clamp(70.0, 128.0);
                final iconCenterX = (nav.activePage + 0.5) * slotWidth;
                final actualLensLeft = (iconCenterX - lensWidth / 2.0).clamp(
                  0.0,
                  actualWidth - lensWidth,
                );

                return SizedBox(
                  width: actualWidth,
                  height: 105.0,
                  child: Stack(
                    clipBehavior: Clip.none,
                    alignment: Alignment.bottomCenter,
                    children: [
                      // Glass shell smoothly morphing between 50px (single) and 105px (double)
                      AnimatedPositioned(
                        duration: WindChimeMotion.standard,
                        curve: WindChimeMotion.jelly,
                        left: 0,
                        right: 0,
                        bottom: -hiddenShiftY,
                        height: containerHeight,
                        child: AnimatedScale(
                          scale: (_navPressed || _miniPressed)
                              ? WindChimeMotion.scaleContainerPress
                              : 1.0,
                          duration: WindChimeMotion.fast,
                          curve: WindChimeMotion.snappyPress,
                          child: WindChimeGlassContainer(
                            forceBackdropBlur: true,
                            backdropSigma: 10,
                            borderRadius: BorderRadius.circular(25),
                            child: ClipRRect(
                              borderRadius: BorderRadius.circular(25),
                              child: Stack(
                                children: [
                                  // Upper 50px Mini Player bar (`musicbar.css:17-23`)
                                  AnimatedPositioned(
                                    duration: WindChimeMotion.standard,
                                    curve: isDouble
                                        ? Curves.ease
                                        : WindChimeMotion.jelly,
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

                                  // Lower 50px 4-Icon Nav Row (`taskbar.css:44` subtleOvershoot!)
                                  AnimatedPositioned(
                                    duration: WindChimeMotion.standard,
                                    curve: WindChimeMotion.subtleOvershoot,
                                    top: isDouble ? 55 : 0,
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

                      // Material B Crystal Water-Drop Lens (50ms delayed hide/show trail, 300ms jelly!)
                      AnimatedPositioned(
                        duration: WindChimeMotion.standard,
                        curve: WindChimeMotion.jelly,
                        left: actualLensLeft,
                        bottom: -lensHiddenShiftY,
                        width: lensWidth,
                        height: 50,
                        child: IgnorePointer(
                          child: AnimatedScale(
                            scale: _lensFocused
                                ? WindChimeMotion.scaleLensFocus
                                : (_navPressed
                                      ? WindChimeMotion.scaleContainerPress
                                      : 1.0),
                            duration: WindChimeMotion.standard,
                            curve: WindChimeMotion.jelly,
                            child: WindChimeGlassContainer(
                              material: WindChimeGlassMaterial.lens,
                              forceBackdropBlur: _lensFocused,
                              backdropSigma: 3,
                              borderRadius: BorderRadius.circular(25),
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
          final targetColor = selected
              ? glass.accentColor
              : glass.foregroundColor;
          return Expanded(
            child: Center(
              child: TweenAnimationBuilder<Color?>(
                tween: ColorTween(end: targetColor),
                duration: WindChimeMotion.standard,
                curve: Curves.ease,
                builder: (_, color, _) => WindChimeIcon(
                  _navIcons[index],
                  size: 24,
                  color: color ?? targetColor,
                ),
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

    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(25),
        boxShadow: const [
          BoxShadow(
            color: Color.fromRGBO(0, 0, 0, 0.08),
            offset: Offset(1, 1),
            blurRadius: 10,
            blurStyle: BlurStyle.outer,
          ),
        ],
      ),
      child: Stack(
        children: [
          // 2.5px thin progress line across top edge (hides during fullscreen scrub)
          AnimatedPositioned(
            duration: const Duration(milliseconds: 120),
            curve: Curves.ease,
            top: _miniFullscreenScrub ? -3.0 : 0.0,
            left: 0,
            right: 0,
            height: 2.5,
            child: Align(
              alignment: Alignment.topLeft,
              child: FractionallySizedBox(
                widthFactor: progressRatio,
                child: Container(
                  height: 2.5,
                  decoration: BoxDecoration(
                    color: glass.accentColor,
                    borderRadius: BorderRadius.circular(2.5),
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
                    padding: const EdgeInsets.only(left: 12.5, right: 4),
                    child: Row(
                      children: [
                        WindChimeVinylDisc(
                          coverPath: pb.activeThumbCoverPath,
                          size: 26,
                          isPlaying: pb.isPlaying,
                          restingRadiusFraction: 0.25,
                          showShadow: false,
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: ClipRect(
                            child: AnimatedContainer(
                              duration:
                                  (_miniDraggingSong || _conveyorInstantJump)
                                  ? Duration.zero
                                  : WindChimeMotion.standard,
                              curve: WindChimeMotion.jelly,
                              transform: Matrix4.translationValues(
                                _miniDraggingSong
                                    ? _miniDragDx
                                    : _conveyorOffsetX,
                                0,
                                0,
                              ),
                              child: Align(
                                alignment: Alignment.centerLeft,
                                child: WindChimeMarqueeText(
                                  text: title,
                                  style: TextStyle(
                                    fontSize: 13.5,
                                    fontWeight: FontWeight.w600,
                                    color: glass.foregroundStrongColor,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              // Right isolated 50px Play / Pause button with slide-out-right morph
              SizedBox(
                width: 50,
                height: 50,
                child: WindChimeTactileButton(
                  onTap: () => unawaited(rust_pb.togglePlayPause()),
                  pressedScale: WindChimeMotion.scaleIconPress,
                  semanticLabel: pb.isPlaying ? '暂停' : '播放',
                  builder: (_, fg, _) => WindChimeMiniPlayPauseIcon(
                    isPlaying: pb.isPlaying,
                    color: fg,
                    size: 22,
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
