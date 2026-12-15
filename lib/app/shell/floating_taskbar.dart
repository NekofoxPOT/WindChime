import 'dart:async';
import 'dart:ui';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:windchime/app/shell/navigation_state.dart';
import 'package:windchime/app/state/windchime_state.dart';
import 'package:windchime/app/theme/windchime_glass_theme.dart';
import 'package:windchime/app/theme/windchime_l10n.dart';
import 'package:windchime/app/theme/windchime_motion.dart';
import 'package:windchime/app/widgets/capsule_progress_bar.dart';
import 'package:windchime/app/widgets/glass_container.dart';
import 'package:windchime/app/widgets/tactile_glass_button.dart';
import 'package:windchime/app/widgets/windchime_icons.dart';
import 'package:windchime/features/player/play_pause_morph_icon.dart';
import 'package:windchime/features/player/vinyl_cover_disc.dart';
import 'package:windchime/src/rust/api/commands/playback.dart' as rust_pb;

/// 1:1 3-State Floating Liquid Glass Taskbar reproducing `taskbar.css`, `musicbar.css`,
/// and `bg_song_range.css`:
///
/// - `single` (50px): Page 1 Player — lower 4-icon `space-evenly` nav row.
/// - `doubleLayer` (105px): Page 0/2/3 — 50px Mini Player + 5px gap + 50px Nav bar.
/// - `hidden` (Settings Level-2/3 & Modals): Taskbar slides down `125px + bottomInset`
///   flush to viewport bottom (`300ms jelly`), water-drop lens trails `50ms` and slides
///   only `70px + bottomInset` (`300ms jelly`) with zero abrupt overshoot!
/// - Water-drop selector (`.taskbar_page_screen`): strictly ZERO `BackdropFilter` and
///   ZERO milky fill — pure transparent glass + 9-layer optical shadow.
/// - Mini-bar displays filename stem (`Artist - Title`), exact 2.5px double-capsule top
///   progress bar (isolated in its own 5Hz `Consumer`), and smooth `300ms ease` fade-out
///   when releasing the 500ms fullscreen damped scrub overlay.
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

  // Mini Player 3-in-1 compound gesture + 300ms fade-out retention (`bg_song_range.css`)
  bool _miniPressed = false;
  bool _miniDraggingSong = false;
  bool _miniFullscreenScrub = false;
  bool _scrubOverlayMounted = false;
  Timer? _scrubUnmountTimer;
  double _miniDragDx = 0.0;
  double _miniStartGlobalX = 0.0;
  int _scrubStartMs = 0;
  int _scrubPreviewMs = 0;
  int _scrubDurationMs = 0;
  Timer? _miniLongPressTimer;
  double _conveyorOffsetX = 0.0;
  bool _conveyorAnimating = false;
  bool _conveyorInstantJump = false;

  static const double _navIconSize = 25.0;

  static const List<WindChimeIconData> _navIcons = [
    WindChimeIconData.queue,
    WindChimeIconData.play,
    WindChimeIconData.folder,
    WindChimeIconData.settingsGear,
  ];

  @override
  void dispose() {
    _lensFocusTimer?.cancel();
    _lensDelayTimer?.cancel();
    _miniLongPressTimer?.cancel();
    _scrubUnmountTimer?.cancel();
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

  /// Exact `taskbar/js/function.js:17` `space-evenly` center X for icon `i` (`0..3`).
  double _spaceEvenlyIconCenterX(int index, double barWidth) {
    final gap = (barWidth - 4.0 * _navIconSize) / 5.0;
    return gap * (index + 1) + (index + 0.5) * _navIconSize;
  }

  int _indexForLocalDx(double dx, double barWidth) {
    if (barWidth <= 0) return 1;
    int best = 0;
    double bestDist = double.infinity;
    for (int i = 0; i < 4; i++) {
      final dist = (dx - _spaceEvenlyIconCenterX(i, barWidth)).abs();
      if (dist < bestDist) {
        bestDist = dist;
        best = i;
      }
    }
    return best;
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
  // Mini Player 3-in-1 Compound Gesture (doc/03 §2.2 & `bg_song_range.css`)
  // -------------------------------------------------------------------------

  void _showScrubOverlay(int startMs, int durationMs) {
    _scrubUnmountTimer?.cancel();
    _scrubStartMs = startMs;
    _scrubPreviewMs = startMs;
    _scrubDurationMs = durationMs;
    setState(() {
      _scrubOverlayMounted = true;
      _miniFullscreenScrub = true;
    });
  }

  void _dismissScrubOverlayWithFade() {
    _scrubUnmountTimer?.cancel();
    setState(() => _miniFullscreenScrub = false);
    // Exact `event_listener.js:194`: keep BackdropFilter mounted for the 300ms ease fade-out!
    _scrubUnmountTimer = Timer(WindChimeMotion.standard, () {
      _scrubUnmountTimer = null;
      if (!mounted || _miniFullscreenScrub) return;
      setState(() => _scrubOverlayMounted = false);
    });
  }

  void _onMiniPointerDown(PointerDownEvent event) {
    final pos = ref.read(playbackPositionProvider);
    final fallbackDur = ref.read(playbackProvider).durationMs;
    final dur = pos.durationMs > 0 ? pos.durationMs : fallbackDur;
    _miniStartGlobalX = event.position.dx;
    _scrubStartMs = pos.positionMs;
    _scrubPreviewMs = pos.positionMs;
    _scrubDurationMs = dur;

    setState(() {
      _miniPressed = true;
      _miniDraggingSong = false;
      _miniDragDx = 0.0;
    });

    _miniLongPressTimer?.cancel();
    _miniLongPressTimer = Timer(const Duration(milliseconds: 500), () {
      if (!mounted || !_miniPressed || _miniDraggingSong) return;
      final latestPos = ref.read(playbackPositionProvider);
      final latestDur = latestPos.durationMs > 0
          ? latestPos.durationMs
          : ref.read(playbackProvider).durationMs;
      if (latestDur <= 0) return;
      HapticFeedback.mediumImpact();
      ref
          .read(playbackPositionProvider.notifier)
          .setScrubbing(true, previewPositionMs: latestPos.positionMs);
      ref.read(shellNavigationProvider.notifier).setFullscreenScrubActive(true);
      _showScrubOverlay(latestPos.positionMs, latestDur);
    });
  }

  void _onMiniPointerMove(PointerMoveEvent event) {
    if (!_miniPressed) return;
    final dx = event.position.dx - _miniStartGlobalX;

    if (_miniFullscreenScrub) {
      // Exact damped relative mapping: 400px drag = 100% track duration
      final dur = _scrubDurationMs;
      if (dur > 0) {
        final deltaMs = (dx * (dur / 400.0)).round();
        final nextMs = (_scrubStartMs + deltaMs).clamp(0, dur);
        setState(() => _scrubPreviewMs = nextMs);
        ref
            .read(playbackPositionProvider.notifier)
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
      _miniDragDx = 0.0;
    });

    if (wasFullscreenScrub) {
      _dismissScrubOverlayWithFade();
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
      _dismissScrubOverlayWithFade();
      ref.read(shellNavigationProvider.notifier).setFullscreenScrubActive(false);
      ref.read(playbackPositionProvider.notifier).setScrubbing(false);
    }
    setState(() {
      _miniPressed = false;
      _miniDraggingSong = false;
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
    // Strictly select discrete fields only — ZERO 5Hz rebuilds from playbackPositionProvider!
    final activePage = ref.watch(
      shellNavigationProvider.select((s) => s.activePage),
    );
    final mode = ref.watch(
      shellNavigationProvider.select((s) => s.taskbarMode),
    );
    final l10n = ref.watch(windChimeL10nProvider);
    final navLabels = [
      l10n.navQueue,
      l10n.navPlayer,
      l10n.navLibrary,
      l10n.navSettings,
    ];
    final isPlaying = ref.watch(playbackProvider.select((s) => s.isPlaying));
    final miniTitle = ref.watch(
      playbackProvider.select((s) => s.miniBarTitleFor(l10n)),
    );
    final thumbCoverPath = ref.watch(
      playbackProvider.select((s) => s.activeThumbCoverPath),
    );
    final trackId = ref.watch(playbackProvider.select((s) => s.track?.id));

    final glass = WindChimeGlassTheme.of(context);
    final bottomInset = MediaQuery.paddingOf(context).bottom;
    final screenWidth = MediaQuery.sizeOf(context).width;
    final barWidth = (screenWidth * 0.90).clamp(280.0, 520.0);

    final isHidden = mode == TaskbarMode.hidden;
    final isDouble = mode == TaskbarMode.doubleLayer;
    _syncLensHiddenDelay(isHidden);

    // Exact `taskbar.css:10-35, 113-127` travel distances:
    // - Taskbar rests at bottom `20 + bottomInset` with height `105` (or `50` single).
    //   Hiding moves it strictly to `top: 100vh` -> exact travel = `125 + bottomInset` (or `70 + bottomInset`).
    // - Water-drop lens (`height: 50`) rests at bottom `20 + bottomInset`.
    //   Hiding after 50ms moves it strictly to `top: 100vh` -> exact travel = `70 + bottomInset`!
    final double containerHeight = isDouble ? 105.0 : 50.0;
    final double hiddenShiftY = isHidden
        ? (containerHeight + 20.0 + bottomInset)
        : 0.0;
    final double lensHiddenShiftY = _lensHiddenDelayed
        ? (70.0 + bottomInset)
        : 0.0;

    return Stack(
      children: [
        // True Progressive Gaussian Blur (`0 <-> 10px`, `300ms ease`) Fullscreen Scrub Overlay
        if (_scrubOverlayMounted)
          Positioned.fill(
            child: IgnorePointer(
              ignoring: true,
              child: TweenAnimationBuilder<double>(
                tween: Tween<double>(
                  begin: 0.0,
                  end: _miniFullscreenScrub ? 1.0 : 0.0,
                ),
                duration: WindChimeMotion.standard,
                curve: Curves.ease,
                builder: (context, t, _) {
                  final clamped = t.clamp(0.0, 1.0);
                  final sigma = clamped * 10.0;
                  final Widget content = Container(
                    color: Colors.black.withValues(alpha: 0.02 * clamped),
                    alignment: const Alignment(0, 0.34), // ~67% viewport height
                    padding: const EdgeInsets.symmetric(horizontal: 28),
                    child: Opacity(
                      opacity: clamped,
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            '${formatDurationMs(_scrubPreviewMs)} / ${formatDurationMs(_scrubDurationMs)}',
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
                              durationMs: _scrubDurationMs,
                              height: 10,
                              showTimeLabels: false,
                              interactive: false,
                            ),
                          ),
                        ],
                      ),
                    ),
                  );
                  if (sigma <= 0.05) {
                    return content;
                  }
                  return BackdropFilter(
                    filter: ImageFilter.blur(sigmaX: sigma, sigmaY: sigma),
                    child: content,
                  );
                },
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
                // Exact `taskbar.css:91` (`width: 25vw`) centered on `space-evenly` icon!
                final lensWidth = (screenWidth * 0.25).clamp(72.0, 130.0);
                final iconCenterX = _spaceEvenlyIconCenterX(
                  activePage,
                  actualWidth,
                );
                final actualLensLeft = (iconCenterX - lensWidth / 2.0).clamp(
                  -6.0,
                  actualWidth - lensWidth + 6.0,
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
                          child: ClipRRect(
                            borderRadius: BorderRadius.circular(25),
                            child: Stack(
                              children: [
                                Positioned.fill(
                                  child: WindChimeGlassContainer(
                                    forceBackdropBlur: true,
                                    backdropSigma: 10,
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
                                            glass: glass,
                                            isPlaying: isPlaying,
                                            miniVisible: isDouble && !isHidden,
                                            title: miniTitle,
                                            thumbCoverPath: thumbCoverPath,
                                            trackId: trackId,
                                            l10n: l10n,
                                          ),
                                        ),

                                        // Lower 50px 4-Icon Nav Row (`taskbar.css:44` subtleOvershoot!)
                                        AnimatedPositioned(
                                          duration: WindChimeMotion.standard,
                                          curve:
                                              WindChimeMotion.subtleOvershoot,
                                          top: isDouble ? 55 : 0,
                                          left: 0,
                                          right: 0,
                                          height: 50,
                                          child: _buildNavIconRow(
                                            activePage,
                                            glass,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ),

                                // Crisp 3px Double-Capsule Top Progress Bar rendered ABOVE glass specular
                                // rim so Sakura Pink stays 100% vivid (`musicbar.css:102-117`)!
                                if (isDouble)
                                  AnimatedPositioned(
                                    duration: const Duration(milliseconds: 100),
                                    curve: Curves.ease,
                                    top: _miniFullscreenScrub ? -3.0 : 0.0,
                                    left: 0,
                                    right: 0,
                                    height: 3.0,
                                    child: const IgnorePointer(
                                      child: _MiniBarTopProgressLine(),
                                    ),
                                  ),
                              ],
                            ),
                          ),
                        ),
                      ),

                      // Material B Crystal Water-Drop Lens (ZERO blur, ZERO milky fill, 50ms delayed hide/show!)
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
                            child: RepaintBoundary(
                              child: WindChimeGlassContainer(
                                material: WindChimeGlassMaterial.lens,
                                borderRadius: BorderRadius.circular(25),
                                child: const SizedBox.expand(),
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
                                    label: navLabels[index],
                                    selected: index == activePage,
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

  /// Exact `taskbar.css:54-65`: `justify-content: space-evenly`, `25×25px` SVG icons.
  Widget _buildNavIconRow(int activePage, WindChimeGlassTheme glass) {
    return ExcludeSemantics(
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceEvenly,
        children: List.generate(4, (index) {
          final selected = index == activePage;
          final targetColor = selected
              ? glass.accentColor
              : glass.foregroundColor;
          return SizedBox(
            width: _navIconSize,
            height: _navIconSize,
            child: TweenAnimationBuilder<Color?>(
              tween: ColorTween(end: targetColor),
              duration: WindChimeMotion.standard,
              curve: Curves.ease,
              builder: (_, color, _) => WindChimeIcon(
                _navIcons[index],
                size: _navIconSize,
                color: color ?? targetColor,
              ),
            ),
          );
        }),
      ),
    );
  }

  Widget _buildMiniPlayerRow({
    required WindChimeGlassTheme glass,
    required bool isPlaying,
    required bool miniVisible,
    required String title,
    required String? thumbCoverPath,
    required Object? trackId,
    required WindChimeL10n l10n,
  }) {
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
      child: Row(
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
                          coverPath: thumbCoverPath,
                          size: 25,
                          isPlaying: isPlaying,
                          trackKey: trackId,
                          // Pause Ticker when hidden on Page 1 to save 120fps frames!
                          active: miniVisible,
                          restingRadiusFraction: 0.25,
                          showShadow: false,
                        ),
                        const SizedBox(width: 12.5),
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
                                child: Text(
                                  title,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 13,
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
                  onTap: () {
                    if (trackId == null) return;
                    unawaited(rust_pb.togglePlayPause());
                  },
                  pressedScale: WindChimeMotion.scaleIconPress,
                  semanticLabel: isPlaying ? l10n.pause : l10n.play,
                  builder: (_, fg, _) => WindChimeMiniPlayPauseIcon(
                    isPlaying: isPlaying,
                    color: fg,
                    size: 25,
                  ),
                ),
              ),
            ],
      ),
    );
  }
}

/// Isolated 5Hz consumer painting the exact `musicbar.css:102-117` 2.5px double-capsule
/// progress bar with `100ms ease` smooth retract when resetting to `0`.
class _MiniBarTopProgressLine extends ConsumerStatefulWidget {
  const _MiniBarTopProgressLine();

  @override
  ConsumerState<_MiniBarTopProgressLine> createState() =>
      _MiniBarTopProgressLineState();
}

class _MiniBarTopProgressLineState
    extends ConsumerState<_MiniBarTopProgressLine> {
  double _prevRatio = 0.0;
  bool _animateReset = false;
  Timer? _resetTimer;

  @override
  void dispose() {
    _resetTimer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final ratio = ref.watch(playbackPositionProvider.select((s) => s.ratio));
    final accent = WindChimeGlassTheme.of(context).accentColor;

    if (ratio == 0.0 && _prevRatio > 0.0 && !_animateReset) {
      _resetTimer?.cancel();
      _animateReset = true;
      _resetTimer = Timer(const Duration(milliseconds: 100), () {
        if (mounted) setState(() => _animateReset = false);
      });
    }
    _prevRatio = ratio;

    return TweenAnimationBuilder<double>(
      tween: Tween<double>(end: ratio),
      duration: _animateReset
          ? const Duration(milliseconds: 100)
          : Duration.zero,
      curve: Curves.ease,
      builder: (_, animatedRatio, _) => CustomPaint(
        painter: _MiniDoubleCapsulePainter(
          ratio: animatedRatio,
          color: accent,
        ),
      ),
    );
  }
}

class _MiniDoubleCapsulePainter extends CustomPainter {
  const _MiniDoubleCapsulePainter({required this.ratio, required this.color});

  final double ratio;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty || ratio <= 0.0001) return;
    final fillRight = ratio.clamp(0.0, 1.0) * size.width;
    final rect = Rect.fromLTRB(-fillRight, 0, fillRight, size.height);
    final rrect = RRect.fromRectAndRadius(
      rect,
      Radius.circular(size.height),
    );
    canvas.drawRRect(
      rrect,
      Paint()
        ..color = color
        ..isAntiAlias = true,
    );
  }

  @override
  bool shouldRepaint(covariant _MiniDoubleCapsulePainter oldDelegate) {
    return oldDelegate.ratio != ratio || oldDelegate.color != color;
  }
}
