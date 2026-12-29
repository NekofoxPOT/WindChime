import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' show ImageFilter;

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:windchime/core/l10n/windchime_l10n.dart';
import 'package:windchime/core/platform/platform_bridge.dart';
import 'package:windchime/core/platform/windchime_haptics.dart';
import 'package:windchime/core/state/navigation_state.dart';
import 'package:windchime/core/state/windchime_state.dart';
import 'package:windchime/src/rust/api/commands/playback.dart' as rust_pb;
import 'package:windchime/ui/agile_ui/agile_ui_theme.dart';
import 'package:windchime/ui/agile_ui/pages/agile_library_page.dart';
import 'package:windchime/ui/agile_ui/pages/agile_player_overlay.dart';
import 'package:windchime/ui/agile_ui/pages/agile_queue_page.dart';
import 'package:windchime/ui/agile_ui/pages/agile_settings_page.dart';
import 'package:windchime/ui/agile_ui/widgets/agile_mini_disc_capsule.dart';

/// Root Shell for `agile_ui` (灵动):
///
/// - Horizontal sliding `.page_track` (`0: 播放列表` | `1: 文件管理` | `2: 设置`).
/// - Interactive Split Floating Bottom Dock (`Agile #1, #2, #6`):
///   - Zero-gap progress ring tightly hugging the circular album cover.
///   - Left/Right dock side swap & expandable Detail Mode showing Title/Artist while smoothly
///     squeezing the menu pill:
///     - When on right: pull left slightly -> Detail Mode; push right -> Circle Mode;
///       pull left across -> swap into Left Mode.
///     - When on left: pull right slightly -> Detail Mode; push left -> Circle Mode;
///       pull right across -> swap into Right Mode.
///   - Vertical drag (both Circle & Detail modes): swipe up/down -> next/previous track.
///   - Tap: Circle mode -> open Player (`一镜到底`); Detail mode -> tap circle Play/Pause,
///     tap title/artist -> open Player (`一镜到底`).
class WindChimeAgileShellPage extends ConsumerStatefulWidget {
  const WindChimeAgileShellPage({super.key, this.autoStartEngine = true});

  final bool autoStartEngine;

  @override
  ConsumerState<WindChimeAgileShellPage> createState() =>
      _WindChimeAgileShellPageState();
}

enum _DiscDragAxis { none, horizontal, vertical }

class _WindChimeAgileShellPageState
    extends ConsumerState<WindChimeAgileShellPage>
    with SingleTickerProviderStateMixin {
  static const int _pageQueue = 0;
  static const int _pageLibrary = 1;
  static const int _pageSettings = 2;

  static const double _dockHeight = 58.0;
  static const double _dockGap = 10.0;

  final GlobalKey _shellStackKey = GlobalKey();
  final GlobalKey _miniDiscCoverKey = GlobalKey();

  late final PageController _pageController;
  late final AnimationController _playerOverlayCtrl;

  int _activeTrackPage = _pageQueue;
  bool _playerOpen = false;
  bool _playerMounted = false;
  Rect? _discCoverRect;

  // Agile #6 + Phase 2 & 3 dock state machine
  bool _discOnRight = true;
  bool _discExpanded = false;
  bool _titleScrubActive = false;
  int _verticalSlideDir = 1;
  _DiscDragAxis _dragAxis = _DiscDragAxis.none;
  double _dragAccumX = 0.0;
  double _dragAccumY = 0.0;
  bool _expandTickFired = false;
  bool _verticalTickFired = false;

  // Continuous 100%-WYSIWYG side-swap state machine (zero teleport, zero dead-zone)
  bool _inSwapMode = false;
  bool _liveTargetRight = true;
  bool _liveTargetExpanded = false;
  double _swapEngageInwardDx = 0.0;

  double _titleSlotWidthFor(double totalW) =>
      ((totalW * 0.48 - _dockHeight) * 0.62).clamp(76.0, 112.0);

  @override
  void initState() {
    super.initState();
    final navPage = ref.read(shellNavigationProvider).activePage;
    // Root default page is Queue (`播放列表`, Page 0 — Agile Phase 2 #2.9).
    _activeTrackPage = switch (navPage) {
      ShellPageIndex.library => _pageLibrary,
      ShellPageIndex.settings => _pageSettings,
      _ => _pageQueue,
    };
    _pageController = PageController(initialPage: _activeTrackPage);

    _playerOverlayCtrl = AnimationController(
      vsync: this,
      duration: AgileUiMotion.playerOverlayDuration,
      reverseDuration: AgileUiMotion.playerOverlayReverse,
    )..addStatusListener((status) {
        if (status == AnimationStatus.dismissed && !_playerOpen && mounted) {
          // Silently reset Lyrics mode offscreen AFTER close completes (zero cover jump!)
          if (ref.read(shellNavigationProvider).playerLyricsVisible) {
            ref
                .read(shellNavigationProvider.notifier)
                .setPlayerLyricsVisible(false);
          }
          setState(() => _playerMounted = false);
        }
      });

    if (widget.autoStartEngine) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          unawaited(ref.read(engineControllerProvider).start());
        }
      });
    }
  }

  @override
  void dispose() {
    _pageController.dispose();
    _playerOverlayCtrl.dispose();
    super.dispose();
  }

  void _switchTrackPage(int page) {
    final clamped = page.clamp(0, 2);
    if (_playerOpen) {
      _closePlayer();
    }
    if (_activeTrackPage != clamped) {
      setState(() => _activeTrackPage = clamped);
      if (_pageController.hasClients) {
        unawaited(
          _pageController.animateToPage(
            clamped,
            duration: AgileUiMotion.pageTrackDuration,
            curve: AgileUiMotion.pageTrackCurve,
          ),
        );
      }
    }
    final mapped = switch (clamped) {
      _pageQueue => ShellPageIndex.queue,
      _pageSettings => ShellPageIndex.settings,
      _ => ShellPageIndex.library,
    };
    ref.read(shellNavigationProvider.notifier).setPage(mapped);
  }

  Rect? _measureMiniDiscCoverRect() {
    final coverBox =
        _miniDiscCoverKey.currentContext?.findRenderObject() as RenderBox?;
    final stackBox =
        _shellStackKey.currentContext?.findRenderObject() as RenderBox?;
    if (coverBox == null ||
        stackBox == null ||
        !coverBox.hasSize ||
        !stackBox.hasSize) {
      return null;
    }
    final topLeft = coverBox.localToGlobal(Offset.zero, ancestor: stackBox);
    return topLeft & coverBox.size;
  }

  void _openPlayer() {
    if (_playerOpen) return;
    WindChimeHaptics.tap();
    final rect = _measureMiniDiscCoverRect();
    setState(() {
      _discCoverRect = rect;
      _playerOpen = true;
      _playerMounted = true;
    });
    _playerOverlayCtrl.forward();
  }

  bool _closePlayer() {
    if (!_playerOpen) return false;
    final rect = _measureMiniDiscCoverRect();
    setState(() {
      if (rect != null) _discCoverRect = rect;
      _playerOpen = false;
    });
    _playerOverlayCtrl.reverse();
    return true;
  }

  /// Hierarchical Back handler matching `angle_ui/js/app.js:97-125`.
  bool _handleBack() {
    final nav = ref.read(shellNavigationProvider);
    final navNotifier = ref.read(shellNavigationProvider.notifier);

    if (_playerOpen) {
      if (nav.playerLyricsVisible) {
        navNotifier.setPlayerLyricsVisible(false);
        return true;
      }
      _closePlayer();
      return true;
    }

    if (_activeTrackPage == _pageSettings &&
        nav.settingsSubPage != SettingsSubPage.root) {
      navNotifier.consumeBack();
      return true;
    }

    if (_activeTrackPage == _pageLibrary) {
      if (nav.librarySearchOpen) {
        navNotifier.setLibrarySearchOpen(false);
        return true;
      }
      if (nav.libraryDrillDown != null) {
        final drill = nav.libraryDrillDown!;
        if (drill.tab == LibraryTabId.folders && drill.folderStack.length > 1) {
          navNotifier.jumpFolderBreadcrumb(drill.folderStack.length - 2);
        } else {
          navNotifier.consumeBack();
        }
        return true;
      }
    }

    // Root fallback page is Queue (`播放列表` — Agile Phase 2 #2.9).
    if (_activeTrackPage != _pageQueue) {
      _switchTrackPage(_pageQueue);
      return true;
    }
    return false;
  }

  // -------------------------------------------------------------------------
  // Agile #6 Play-Disc Gesture Handlers (Axis-locked: Horizontal expand/swap, Vertical skip)
  // -------------------------------------------------------------------------

  void _onDiscPanStart(DragStartDetails _) {
    if (_titleScrubActive) return;
    _dragAxis = _DiscDragAxis.none;
    _dragAccumX = 0.0;
    _dragAccumY = 0.0;
    _expandTickFired = false;
    _verticalTickFired = false;
    _inSwapMode = false;
    _liveTargetRight = _discOnRight;
    _liveTargetExpanded = _discExpanded;
    _swapEngageInwardDx = 0.0;
  }

  void _onDiscPanUpdate(DragUpdateDetails d, double dockWidth) {
    if (_titleScrubActive) return;
    _dragAccumX += d.delta.dx;
    _dragAccumY += d.delta.dy;

    if (_dragAxis == _DiscDragAxis.none) {
      final dist = math.sqrt(
        _dragAccumX * _dragAccumX + _dragAccumY * _dragAccumY,
      );
      if (dist < 8.0) return;
      _dragAxis = _dragAccumX.abs() >= _dragAccumY.abs()
          ? _DiscDragAxis.horizontal
          : _DiscDragAxis.vertical;
    }

    if (_dragAxis == _DiscDragAxis.vertical) {
      if (!_verticalTickFired && _dragAccumY.abs() >= 28.0) {
        _verticalTickFired = true;
        WindChimeHaptics.tick();
      } else if (_verticalTickFired && _dragAccumY.abs() < 22.0) {
        _verticalTickFired = false;
      }
      setState(() {});
      return;
    }

    // Horizontal axis: inwardDx > 0 pulls toward the menu bar / opposite side.
    final double titleW = _titleSlotWidthFor(dockWidth);
    final double expW = _dockHeight + titleW;
    final double inwardDx = _discOnRight ? -_dragAccumX : _dragAccumX;

    // Trigger continuous glide swap mode with 0.0px discontinuity!
    if (!_inSwapMode) {
      if (_discExpanded && inwardDx > 6.0) {
        _inSwapMode = true;
        _swapEngageInwardDx = 6.0;
        _liveTargetRight = _discOnRight;
        _liveTargetExpanded = true;
      } else if (!_discExpanded && inwardDx > titleW + 10.0) {
        _inSwapMode = true;
        _swapEngageInwardDx = titleW + 10.0;
        _liveTargetRight = _discOnRight;
        _liveTargetExpanded = true;
      }
    }

    if (_inSwapMode) {
      final double travel = inwardDx - _swapEngageInwardDx;
      final double rawLeft = _discOnRight
          ? (dockWidth - expW - travel)
          : travel;
      final bool nextRight = (rawLeft + expW * 0.5) >= dockWidth * 0.5;
      if (nextRight != _liveTargetRight) {
        _liveTargetRight = nextRight;
        _liveTargetExpanded = true;
        WindChimeHaptics.heavy();
      }

      if (_liveTargetRight != _discOnRight) {
        // Opposite side: collapse to Circle ONLY when pushed past the far screen edge!
        final double overPush = _liveTargetRight
            ? ((rawLeft + expW) - dockWidth)
            : (-rawLeft);
        if (_liveTargetExpanded && overPush >= 16.0) {
          _liveTargetExpanded = false;
          WindChimeHaptics.tick();
        } else if (!_liveTargetExpanded && overPush < 4.0) {
          _liveTargetExpanded = true;
          WindChimeHaptics.tick();
        }
      } else {
        _liveTargetExpanded = true;
        if (inwardDx < _swapEngageInwardDx - 12.0) {
          _inSwapMode = false;
        }
      }
      setState(() {});
      return;
    }

    if (!_expandTickFired &&
        ((!_discExpanded && inwardDx >= 28.0) ||
            (_discExpanded && inwardDx <= -28.0))) {
      _expandTickFired = true;
      WindChimeHaptics.tick();
    }
    setState(() {});
  }

  void _onDiscPanEnd(DragEndDetails d, double dockWidth) {
    if (_titleScrubActive) return;
    final axis = _dragAxis;
    final dx = _dragAccumX;
    final dy = _dragAccumY;
    final vx = d.velocity.pixelsPerSecond.dx;
    final vy = d.velocity.pixelsPerSecond.dy;
    final bool wasSwap = _inSwapMode;
    final bool targetRight = _liveTargetRight;
    final bool targetExpanded = _liveTargetExpanded;
    final double engageDx = _swapEngageInwardDx;

    setState(() {
      _dragAxis = _DiscDragAxis.none;
      _dragAccumX = 0.0;
      _dragAccumY = 0.0;
      _inSwapMode = false;
    });

    if (axis == _DiscDragAxis.vertical) {
      // Swipe UP -> Next track (cover & title slide upward); Swipe DOWN -> Prev track (slide downward)
      if (dy <= -28.0 || (dy <= -16.0 && vy <= -260.0)) {
        WindChimeHaptics.impact();
        setState(() => _verticalSlideDir = 1);
        ref.read(playbackProvider.notifier).hintTrackSwitchDirection(1);
        unawaited(rust_pb.nextTrack());
      } else if (dy >= 28.0 || (dy >= 16.0 && vy >= 260.0)) {
        WindChimeHaptics.impact();
        setState(() => _verticalSlideDir = -1);
        ref.read(playbackProvider.notifier).hintTrackSwitchDirection(-1);
        unawaited(rust_pb.prevTrack());
      }
      return;
    }

    if (axis == _DiscDragAxis.horizontal) {
      final double inwardDx = _discOnRight ? -dx : dx;
      final double inwardVx = _discOnRight ? -vx : vx;

      // 1. 100%-WYSIWYG commit from continuous glide swap mode
      if (wasSwap) {
        if (targetRight != _discOnRight) {
          WindChimeHaptics.impact();
          setState(() {
            _discOnRight = targetRight;
            _discExpanded = targetExpanded;
          });
        } else {
          // Pulled back to origin side -> keep Expanded Detail Mode
          setState(() => _discExpanded = true);
        }
        return;
      }

      // 2. Fast cross-dock flick fallback (commits Expanded unless pushed past far edge)
      final double swapThreshold = (dockWidth * 0.42).clamp(136.0, 204.0);
      if (inwardDx >= swapThreshold ||
          (inwardDx >= 88.0 && inwardVx >= 680.0)) {
        final double titleW = _titleSlotWidthFor(dockWidth);
        final double expW = _dockHeight + titleW;
        final double baseEngage = _discExpanded ? 6.0 : (titleW + 10.0);
        final double travel = inwardDx - (engageDx > 0 ? engageDx : baseEngage);
        final double rawLeft = _discOnRight
            ? (dockWidth - expW - travel)
            : travel;
        final bool nextRight = !_discOnRight;
        final double overPush = nextRight
            ? ((rawLeft + expW) - dockWidth)
            : (-rawLeft);
        final bool pushedToEdge = overPush >= 16.0;
        WindChimeHaptics.impact();
        setState(() {
          _discOnRight = nextRight;
          _discExpanded = !pushedToEdge;
        });
        return;
      }

      // 3. In-place expand from Collapsed Circle Mode
      if (!_discExpanded) {
        if (inwardDx >= 28.0 || (inwardDx >= 16.0 && inwardVx >= 320.0)) {
          WindChimeHaptics.tap();
          setState(() => _discExpanded = true);
        }
        return;
      }

      // 4. In-place collapse from Expanded Detail Mode
      if (inwardDx <= -26.0 || (inwardDx <= -14.0 && inwardVx <= -300.0)) {
        WindChimeHaptics.tap();
        setState(() => _discExpanded = false);
      }
    }
  }

  void _onDiscPanCancel() {
    setState(() {
      _dragAxis = _DiscDragAxis.none;
      _dragAccumX = 0.0;
      _dragAccumY = 0.0;
      _inSwapMode = false;
      _liveTargetRight = _discOnRight;
      _liveTargetExpanded = _discExpanded;
    });
  }

  @override
  Widget build(BuildContext context) {
    if (widget.autoStartEngine) {
      final readyOrErrored = ref.watch(
        engineBootstrapProvider.select((s) => s.ready || s.error != null),
      );
      if (!readyOrErrored) {
        return const Scaffold(
          backgroundColor: AgileUiColors.bg,
          body: SizedBox.expand(),
        );
      }
    }

    final l10n = ref.watch(windChimeL10nProvider);
    final bottomInset = MediaQuery.paddingOf(context).bottom;

    final overlayStyle = SystemUiOverlayStyle.light.copyWith(
      statusBarColor: Colors.transparent,
      systemNavigationBarColor: Colors.transparent,
      systemNavigationBarIconBrightness: Brightness.light,
    );

    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: overlayStyle,
      child: PopScope(
        canPop: false,
        onPopInvokedWithResult: (didPop, _) {
          if (didPop) return;
          if (!_handleBack()) {
            unawaited(WindChimePlatformBridge.instance.moveToBackground());
          }
        },
        child: Scaffold(
          backgroundColor: AgileUiColors.bg,
          resizeToAvoidBottomInset: false,
          body: Stack(
            key: _shellStackKey,
            fit: StackFit.expand,
            children: [
              // Main Shell (Pages + bottom fade + dock) subtly recedes & blurs behind the
              // Sleep-Timer-style expanding 1-shot Player overlay (Agile Phase 3 #3)!
              AnimatedBuilder(
                animation: _playerOverlayCtrl,
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    // Layer 1: Horizontal sliding page track (Queue | Library | Settings)
                    PageView(
                      controller: _pageController,
                      physics: const NeverScrollableScrollPhysics(),
                      children: [
                        AgileQueuePage(onOpenPlayer: _openPlayer),
                        AgileLibraryPage(
                          onOpenPlayer: _openPlayer,
                          onOpenSettingsFolders: () {
                            _switchTrackPage(_pageSettings);
                            ref
                                .read(shellNavigationProvider.notifier)
                                .openSettingsSubPage(
                                  SettingsSubPage.folderManager,
                                );
                          },
                        ),
                        const AgileSettingsPage(),
                      ],
                    ),

                    // Layer 2: Exact `#app::after` bottom pure-black fade veil
                    Positioned(
                      left: 0,
                      right: 0,
                      bottom: 0,
                      height: 78.0 + bottomInset + 26.0,
                      child: IgnorePointer(
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            gradient: LinearGradient(
                              begin: Alignment.bottomCenter,
                              end: Alignment.topCenter,
                              stops: const [0.0, 0.74, 1.0],
                              colors: [
                                AgileUiColors.bg,
                                AgileUiColors.bg,
                                AgileUiColors.bg.withValues(alpha: 0.0),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),

                    // Layer 3: Interactive Split Floating Dock (live side swap + Expandable Detail Mode)
                    Positioned(
                      left: 12,
                      right: 12,
                      bottom: bottomInset + 14,
                      child: Center(
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 520),
                          child: LayoutBuilder(
                            builder: (context, constraints) {
                              final totalW = constraints.maxWidth;
                              final double titleSlotW = _titleSlotWidthFor(
                                totalW,
                              );
                              final double expandedDiscW =
                                  _dockHeight + titleSlotW;

                              final bool draggingH =
                                  _dragAxis == _DiscDragAxis.horizontal;
                              final bool draggingV =
                                  _dragAxis == _DiscDragAxis.vertical;
                              final bool inSwap = draggingH && _inSwapMode;
                              final double inwardDx = draggingH
                                  ? (_discOnRight
                                        ? -_dragAccumX
                                        : _dragAccumX)
                                  : 0.0;

                              final bool effectiveDiscOnRight;
                              final bool effectiveExpanded;
                              final double liveDiscW;
                              final double discLeft;
                              final double navW;
                              final double navLeft;

                              if (inSwap) {
                                effectiveDiscOnRight = _liveTargetRight;
                                effectiveExpanded = _liveTargetExpanded;
                                final double travel =
                                    inwardDx - _swapEngageInwardDx;
                                final double rawLeft = _discOnRight
                                    ? (totalW - expandedDiscW - travel)
                                    : travel;
                                liveDiscW = _liveTargetExpanded
                                    ? expandedDiscW
                                    : _dockHeight;
                                discLeft = _liveTargetExpanded
                                    ? rawLeft.clamp(
                                        0.0,
                                        math.max(0.0, totalW - expandedDiscW),
                                      )
                                    : (_liveTargetRight
                                          ? (totalW - _dockHeight)
                                          : 0.0);
                                navW = math.max(
                                  124.0,
                                  totalW - liveDiscW - _dockGap,
                                );
                                navLeft = _liveTargetRight
                                    ? 0.0
                                    : (liveDiscW + _dockGap);
                              } else if (draggingH) {
                                effectiveDiscOnRight = _discOnRight;
                                final double baseW = _discExpanded
                                    ? expandedDiscW
                                    : _dockHeight;
                                liveDiscW = (baseW + inwardDx).clamp(
                                  _dockHeight,
                                  expandedDiscW,
                                );
                                discLeft = _discOnRight
                                    ? (totalW - liveDiscW)
                                    : 0.0;
                                navW = math.max(
                                  124.0,
                                  totalW - liveDiscW - _dockGap,
                                );
                                navLeft = _discOnRight
                                    ? 0.0
                                    : (liveDiscW + _dockGap);
                                effectiveExpanded =
                                    liveDiscW > _dockHeight + 18.0;
                              } else {
                                effectiveDiscOnRight = _discOnRight;
                                effectiveExpanded = _discExpanded;
                                liveDiscW = _discExpanded
                                    ? expandedDiscW
                                    : _dockHeight;
                                discLeft = _discOnRight
                                    ? (totalW - liveDiscW)
                                    : 0.0;
                                navW = math.max(
                                  124.0,
                                  totalW - liveDiscW - _dockGap,
                                );
                                navLeft = _discOnRight
                                    ? 0.0
                                    : (liveDiscW + _dockGap);
                              }

                              final double verticalOffset = draggingV
                                  ? (_dragAccumY * 0.28).clamp(-16.0, 16.0)
                                  : 0.0;

                              final bool compactNavIcons =
                                  effectiveExpanded || navW < 252.0;

                              final Duration discDur =
                                  (inSwap && !_liveTargetExpanded)
                                  ? const Duration(milliseconds: 200)
                                  : (draggingH
                                        ? Duration.zero
                                        : const Duration(milliseconds: 280));
                              final Duration navDur = (draggingH && !inSwap)
                                  ? Duration.zero
                                  : const Duration(milliseconds: 260);
                              const Curve layoutCurve = Cubic(
                                0.22,
                                1.0,
                                0.36,
                                1.0,
                              );

                              return SizedBox(
                                height: _dockHeight,
                                child: Stack(
                                  clipBehavior: Clip.none,
                                  children: [
                                    // Floating `.nav_pill` smoothly sliding while finger holds (Agile #4)!
                                    AnimatedPositioned(
                                      duration: navDur,
                                      curve: layoutCurve,
                                      left: navLeft,
                                      top: 0,
                                      width: navW,
                                      height: _dockHeight,
                                      child: Container(
                                        key: const ValueKey<String>(
                                          'agile_nav_pill',
                                        ),
                                        padding: const EdgeInsets.all(6),
                                        decoration: BoxDecoration(
                                          color: AgileUiColors.dockBg,
                                          borderRadius: BorderRadius.circular(
                                            999,
                                          ),
                                          border: Border.all(
                                            color: AgileUiColors.line,
                                            width: 1.0,
                                          ),
                                          boxShadow: const [
                                            BoxShadow(
                                              color: Color.fromRGBO(
                                                0,
                                                0,
                                                0,
                                                0.60,
                                              ),
                                              offset: Offset(0, 10),
                                              blurRadius: 30,
                                            ),
                                          ],
                                        ),
                                        child: Row(
                                          children: [
                                            _AgilePillTab(
                                              label: l10n.playlistHeaderTitle,
                                              icon: Icons.queue_music_rounded,
                                              compact: compactNavIcons,
                                              active:
                                                  _activeTrackPage ==
                                                  _pageQueue,
                                              onTap: () {
                                                WindChimeHaptics.tap();
                                                _switchTrackPage(_pageQueue);
                                              },
                                            ),
                                            const SizedBox(width: 4),
                                            _AgilePillTab(
                                              label: l10n.libraryHeaderTitle,
                                              icon: Icons.folder_rounded,
                                              compact: compactNavIcons,
                                              active:
                                                  _activeTrackPage ==
                                                  _pageLibrary,
                                              onTap: () {
                                                WindChimeHaptics.tap();
                                                _switchTrackPage(_pageLibrary);
                                              },
                                            ),
                                            const SizedBox(width: 4),
                                            _AgilePillTab(
                                              label: l10n.settingsTitle,
                                              icon: Icons.settings_rounded,
                                              compact: compactNavIcons,
                                              active:
                                                  _activeTrackPage ==
                                                  _pageSettings,
                                              onTap: () {
                                                WindChimeHaptics.tap();
                                                _switchTrackPage(_pageSettings);
                                              },
                                            ),
                                          ],
                                        ),
                                      ),
                                    ),

                                    // Interactive Play Disc / Detail Pill (zero jump — glued to edge!)
                                    AnimatedPositioned(
                                      duration: discDur,
                                      curve: layoutCurve,
                                      left: discLeft,
                                      top: verticalOffset,
                                      width: liveDiscW,
                                      height: _dockHeight,
                                      child: GestureDetector(
                                        behavior: HitTestBehavior.opaque,
                                        onPanStart: _onDiscPanStart,
                                        onPanUpdate: (d) =>
                                            _onDiscPanUpdate(d, totalW),
                                        onPanEnd: (d) =>
                                            _onDiscPanEnd(d, totalW),
                                        onPanCancel: _onDiscPanCancel,
                                        child: AnimatedBuilder(
                                          animation: _playerOverlayCtrl,
                                          builder: (context, child) {
                                            final hideDiscHero =
                                                _playerMounted &&
                                                _playerOverlayCtrl.value >
                                                    0.001;
                                            return AnimatedScale(
                                              scale:
                                                  (inSwap &&
                                                      _liveTargetExpanded)
                                                  ? 1.03
                                                  : 1.0,
                                              duration: const Duration(
                                                milliseconds: 160,
                                              ),
                                              curve: Curves.easeOutCubic,
                                              child: AgileMiniDiscCapsule(
                                                coverKey: _miniDiscCoverKey,
                                                expanded: effectiveExpanded,
                                                discOnRight:
                                                    effectiveDiscOnRight,
                                                hideHeroCoverAndIcon:
                                                    hideDiscHero,
                                                slideDirectionHint:
                                                    _verticalSlideDir,
                                                onTitleScrubActiveChanged:
                                                    (active) {
                                                      if (_titleScrubActive !=
                                                              active &&
                                                          mounted) {
                                                        setState(() {
                                                          _titleScrubActive =
                                                              active;
                                                          if (active) {
                                                            _dragAxis =
                                                                _DiscDragAxis
                                                                    .none;
                                                            _dragAccumX = 0.0;
                                                            _dragAccumY = 0.0;
                                                            _inSwapMode = false;
                                                          }
                                                        });
                                                      }
                                                    },
                                                onTapCircle: () {
                                                  if (_discExpanded) {
                                                    // Detail Mode: tapping circle toggles Play/Pause!
                                                    WindChimeHaptics.impact();
                                                    unawaited(
                                                      rust_pb.togglePlayPause(),
                                                    );
                                                  } else {
                                                    // Circle Mode: tapping circle opens Player (一镜到底)!
                                                    _openPlayer();
                                                  }
                                                },
                                                onTapInfoArea: _openPlayer,
                                              ),
                                            );
                                          },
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
                  ],
                ),
                builder: (context, shellChild) {
                  final rawT = _playerOverlayCtrl.value.clamp(0.0, 1.0);
                  if (rawT <= 0.001 || rawT >= 0.999) {
                    return shellChild!;
                  }
                  final reversing =
                      _playerOverlayCtrl.status == AnimationStatus.reverse;
                  final masterT = reversing
                      ? (1.0 -
                            AgileUiMotion.playerMasterCloseCurve.transform(
                              1.0 - rawT,
                            ))
                      : AgileUiMotion.playerMasterOpenCurve.transform(rawT);
                  final t = masterT.clamp(0.0, 1.0);
                  final sigma = (10.0 * t).clamp(0.0, 10.0);
                  return RepaintBoundary(
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        Transform.scale(
                          scale: 1.0 - 0.055 * t,
                          child: sigma > 0.05
                              ? ImageFiltered(
                                  imageFilter: ImageFilter.blur(
                                    sigmaX: sigma,
                                    sigmaY: sigma,
                                  ),
                                  child: shellChild,
                                )
                              : shellChild,
                        ),
                        IgnorePointer(
                          child: ColoredBox(
                            color: Colors.black.withValues(alpha: 0.22 * t),
                          ),
                        ),
                      ],
                    ),
                  );
                },
              ),

              // Layer 4: Seamless Sleep-Timer-Style Expanding Fullscreen Player Overlay (`一镜到底`)
              if (_playerMounted)
                Positioned.fill(
                  child: IgnorePointer(
                    ignoring: !_playerOpen,
                    child: AgilePlayerOverlay(
                      animation: _playerOverlayCtrl,
                      sourceCoverRect: _discCoverRect,
                      discOnRight: _discOnRight,
                      onClose: _closePlayer,
                      onOpenQueue: () {
                        _closePlayer();
                        _switchTrackPage(_pageQueue);
                      },
                    ),
                  ),
                ),

              // Layer 5: Floating toast banner
              const _AgileToastBanner(),
            ],
          ),
        ),
      ),
    );
  }
}

class _AgilePillTab extends StatelessWidget {
  const _AgilePillTab({
    required this.label,
    required this.icon,
    required this.compact,
    required this.active,
    required this.onTap,
  });

  final String label;
  final IconData icon;
  final bool compact;
  final bool active;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Expanded(
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 160),
          curve: Curves.easeOut,
          height: 46,
          padding: const EdgeInsets.symmetric(horizontal: 4),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(999),
            color: active ? AgileUiColors.surfaceActive : Colors.transparent,
          ),
          alignment: Alignment.center,
          child: AnimatedSwitcher(
            duration: const Duration(milliseconds: 160),
            switchInCurve: Curves.easeOut,
            switchOutCurve: Curves.easeIn,
            child: compact
                ? Icon(
                    icon,
                    key: ValueKey<String>('agile_tab_icon_$label'),
                    size: 20,
                    color: active ? AgileUiColors.text : AgileUiColors.textSub,
                  )
                : Text(
                    label,
                    key: ValueKey<String>('agile_tab_text_$label'),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: active ? FontWeight.w600 : FontWeight.w500,
                      color: active ? AgileUiColors.text : AgileUiColors.textSub,
                    ),
                  ),
          ),
        ),
      ),
    );
  }
}

class _AgileToastBanner extends ConsumerWidget {
  const _AgileToastBanner();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final toast = ref.watch(toastProvider);
    final topPad = MediaQuery.paddingOf(context).top;

    return Positioned(
      top: topPad + 12,
      left: 24,
      right: 24,
      child: IgnorePointer(
        child: AnimatedSlide(
          offset: toast.visible ? Offset.zero : const Offset(0, -0.35),
          duration: const Duration(milliseconds: 180),
          curve: Curves.easeOutCubic,
          child: AnimatedOpacity(
            opacity: toast.visible ? 1.0 : 0.0,
            duration: const Duration(milliseconds: 160),
            child: Center(
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 9,
                ),
                decoration: BoxDecoration(
                  color: const Color(0xFFF5F5F5),
                  borderRadius: BorderRadius.circular(20),
                ),
                child: Text(
                  toast.message ?? '',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: Color(0xFF141414),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
