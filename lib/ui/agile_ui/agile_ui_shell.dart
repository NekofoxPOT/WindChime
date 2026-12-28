import 'dart:async';
import 'dart:math' as math;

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

  int _activeTrackPage = _pageLibrary;
  bool _playerOpen = false;
  bool _playerMounted = false;
  Rect? _discCoverRect;

  // Agile #6 dock state machine
  bool _discOnRight = true;
  bool _discExpanded = false;
  _DiscDragAxis _dragAxis = _DiscDragAxis.none;
  double _dragAccumX = 0.0;
  double _dragAccumY = 0.0;
  bool _expandTickFired = false;
  bool _swapTickFired = false;
  bool _verticalTickFired = false;

  @override
  void initState() {
    super.initState();
    final navPage = ref.read(shellNavigationProvider).activePage;
    _activeTrackPage = switch (navPage) {
      ShellPageIndex.queue => _pageQueue,
      ShellPageIndex.settings => _pageSettings,
      _ => _pageLibrary,
    };
    _pageController = PageController(initialPage: _activeTrackPage);

    _playerOverlayCtrl = AnimationController(
      vsync: this,
      duration: AgileUiMotion.playerOverlayDuration,
      reverseDuration: AgileUiMotion.playerOverlayReverse,
    )..addStatusListener((status) {
        if (status == AnimationStatus.dismissed && !_playerOpen && mounted) {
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
    if (ref.read(shellNavigationProvider).playerLyricsVisible) {
      ref.read(shellNavigationProvider.notifier).setPlayerLyricsVisible(false);
    }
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
      navNotifier.openSettingsSubPage(SettingsSubPage.root);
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

    if (_activeTrackPage != _pageLibrary) {
      _switchTrackPage(_pageLibrary);
      return true;
    }
    return false;
  }

  // -------------------------------------------------------------------------
  // Agile #6 Play-Disc Gesture Handlers (Axis-locked: Horizontal expand/swap, Vertical skip)
  // -------------------------------------------------------------------------

  void _onDiscPanStart(DragStartDetails _) {
    _dragAxis = _DiscDragAxis.none;
    _dragAccumX = 0.0;
    _dragAccumY = 0.0;
    _expandTickFired = false;
    _swapTickFired = false;
    _verticalTickFired = false;
  }

  void _onDiscPanUpdate(DragUpdateDetails d, double dockWidth) {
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

    // Horizontal axis: inwardDx > 0 pulls toward the menu bar / opposite side!
    final double inwardDx = _discOnRight ? -_dragAccumX : _dragAccumX;
    final double swapThreshold = (dockWidth * 0.40).clamp(124.0, 196.0);

    if (!_swapTickFired && inwardDx >= swapThreshold) {
      _swapTickFired = true;
      WindChimeHaptics.heavy();
    } else if (_swapTickFired && inwardDx < swapThreshold - 16.0) {
      _swapTickFired = false;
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
    final axis = _dragAxis;
    final dx = _dragAccumX;
    final dy = _dragAccumY;
    final vx = d.velocity.pixelsPerSecond.dx;
    final vy = d.velocity.pixelsPerSecond.dy;

    setState(() {
      _dragAxis = _DiscDragAxis.none;
      _dragAccumX = 0.0;
      _dragAccumY = 0.0;
    });

    if (axis == _DiscDragAxis.vertical) {
      // Swipe UP -> Next track; Swipe DOWN -> Previous track
      if (dy <= -28.0 || (dy <= -16.0 && vy <= -260.0)) {
        WindChimeHaptics.impact();
        ref.read(playbackProvider.notifier).hintTrackSwitchDirection(1);
        unawaited(rust_pb.nextTrack());
      } else if (dy >= 28.0 || (dy >= 16.0 && vy >= 260.0)) {
        WindChimeHaptics.impact();
        ref.read(playbackProvider.notifier).hintTrackSwitchDirection(-1);
        unawaited(rust_pb.prevTrack());
      }
      return;
    }

    if (axis == _DiscDragAxis.horizontal) {
      final double inwardDx = _discOnRight ? -dx : dx;
      final double inwardVx = _discOnRight ? -vx : vx;
      final double swapThreshold = (dockWidth * 0.40).clamp(124.0, 196.0);

      // 1. Pulled all the way across -> swap Left <-> Right side!
      if (inwardDx >= swapThreshold ||
          (inwardDx >= swapThreshold * 0.65 && inwardVx >= 750.0)) {
        WindChimeHaptics.impact();
        setState(() {
          _discOnRight = !_discOnRight;
          _discExpanded = false;
        });
        return;
      }

      // 2. Circle Mode -> pull slightly inward -> expand Detail Mode!
      if (!_discExpanded) {
        if (inwardDx >= 28.0 || (inwardDx >= 16.0 && inwardVx >= 320.0)) {
          WindChimeHaptics.tap();
          setState(() => _discExpanded = true);
        }
        return;
      }

      // 3. Detail Mode -> push slightly outward -> collapse back to Circle Mode!
      if (inwardDx <= -28.0 || (inwardDx <= -16.0 && inwardVx <= -320.0)) {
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
                          .openSettingsSubPage(SettingsSubPage.folderManager);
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

              // Layer 3: Interactive Split Floating Dock (Left/Right swap + Expandable Detail Mode)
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
                        final double expandedDiscW = (totalW * 0.48).clamp(
                          158.0,
                          224.0,
                        );
                        final double baseDiscW = _discExpanded
                            ? expandedDiscW
                            : _dockHeight;

                        // Interactive live horizontal drag feedback
                        final bool draggingH =
                            _dragAxis == _DiscDragAxis.horizontal;
                        final bool draggingV =
                            _dragAxis == _DiscDragAxis.vertical;
                        final double inwardDx = draggingH
                            ? (_discOnRight ? -_dragAccumX : _dragAccumX)
                            : 0.0;
                        final double swapThreshold = (totalW * 0.40).clamp(
                          124.0,
                          196.0,
                        );
                        final double liveDiscW = draggingH
                            ? (baseDiscW +
                                      inwardDx.clamp(
                                        _discExpanded
                                            ? -(expandedDiscW - _dockHeight)
                                            : -10.0,
                                        expandedDiscW - baseDiscW + 18.0,
                                      ))
                                  .clamp(_dockHeight, expandedDiscW + 18.0)
                            : baseDiscW;
                        final double navW = math.max(
                          124.0,
                          totalW - liveDiscW - _dockGap,
                        );
                        // Visual horizontal slide preview when pulling far past expand toward swap
                        final double swapCarry = draggingH
                            ? math
                                  .max(0.0, inwardDx - (expandedDiscW - 58.0))
                                  .clamp(0.0, swapThreshold * 0.75)
                            : 0.0;
                        final double discBaseLeft = _discOnRight
                            ? (totalW - liveDiscW)
                            : 0.0;
                        final double navBaseLeft = _discOnRight
                            ? 0.0
                            : (liveDiscW + _dockGap);
                        final double discLeft = (_discOnRight
                                ? (discBaseLeft - swapCarry)
                                : (discBaseLeft + swapCarry))
                            .clamp(0.0, totalW - liveDiscW);
                        final double navLeft = (_discOnRight
                                ? (navBaseLeft + swapCarry * 0.35)
                                : (navBaseLeft - swapCarry * 0.35))
                            .clamp(0.0, totalW - navW);
                        final double verticalOffset = draggingV
                            ? (_dragAccumY * 0.28).clamp(-16.0, 16.0)
                            : 0.0;

                        final bool compactNavIcons = navW < 218.0;
                        final Duration layoutDur = draggingH
                            ? Duration.zero
                            : const Duration(milliseconds: 300);
                        const Curve layoutCurve = Cubic(0.22, 1.0, 0.36, 1.0);

                        return SizedBox(
                          height: _dockHeight,
                          child: Stack(
                            clipBehavior: Clip.none,
                            children: [
                              // Floating `.nav_pill` smoothly sliding & squeezing!
                              AnimatedPositioned(
                                duration: layoutDur,
                                curve: layoutCurve,
                                left: navLeft,
                                top: 0,
                                width: navW,
                                height: _dockHeight,
                                child: Container(
                                  key: const ValueKey<String>('agile_nav_pill'),
                                  padding: const EdgeInsets.all(6),
                                  decoration: BoxDecoration(
                                    color: AgileUiColors.dockBg,
                                    borderRadius: BorderRadius.circular(999),
                                    border: Border.all(
                                      color: AgileUiColors.line,
                                      width: 1.0,
                                    ),
                                    boxShadow: const [
                                      BoxShadow(
                                        color: Color.fromRGBO(0, 0, 0, 0.60),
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
                                        active: _activeTrackPage == _pageQueue,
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
                                            _activeTrackPage == _pageLibrary,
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
                                            _activeTrackPage == _pageSettings,
                                        onTap: () {
                                          WindChimeHaptics.tap();
                                          _switchTrackPage(_pageSettings);
                                        },
                                      ),
                                    ],
                                  ),
                                ),
                              ),

                              // Interactive Play Disc / Detail Pill (`Agile #1, #6`)
                              AnimatedPositioned(
                                duration: layoutDur,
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
                                  onPanEnd: (d) => _onDiscPanEnd(d, totalW),
                                  onPanCancel: _onDiscPanCancel,
                                  child: AnimatedBuilder(
                                    animation: _playerOverlayCtrl,
                                    builder: (context, child) {
                                      final hideDiscHero =
                                          _playerMounted &&
                                          _playerOverlayCtrl.value > 0.01;
                                      return _AgileMiniDiscCapsule(
                                        coverKey: _miniDiscCoverKey,
                                        expanded:
                                            _discExpanded ||
                                            liveDiscW > _dockHeight + 24.0,
                                        discOnRight: _discOnRight,
                                        hideHeroCoverAndIcon: hideDiscHero,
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

              // Layer 4: Seamless 1-Shot Morph Fullscreen Player Overlay (`一镜到底`)
              if (_playerMounted)
                Positioned.fill(
                  child: IgnorePointer(
                    ignoring: !_playerOpen,
                    child: AgilePlayerOverlay(
                      animation: _playerOverlayCtrl,
                      sourceCoverRect: _discCoverRect,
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
          child: compact
              ? Icon(
                  icon,
                  size: 20,
                  color: active ? AgileUiColors.text : AgileUiColors.textSub,
                )
              : Text(
                  label,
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
    );
  }
}

/// Interactive Play Disc / Detail Pill (`Agile #1, #6`):
///
/// - Zero gap between circular progress ring (`3px` stroke) and circular `52×52` album cover!
/// - In Circle Mode (`58×58`): tapping opens Player (`一镜到底`).
/// - In Detail Mode (`expanded`): displays Song Title & Artist beside the circular disc;
///   tapping the circular disc toggles Play/Pause; tapping Title/Artist opens Player (`一镜到底`).
class _AgileMiniDiscCapsule extends ConsumerWidget {
  const _AgileMiniDiscCapsule({
    required this.coverKey,
    required this.expanded,
    required this.discOnRight,
    required this.hideHeroCoverAndIcon,
    required this.onTapCircle,
    required this.onTapInfoArea,
  });

  final GlobalKey coverKey;
  final bool expanded;
  final bool discOnRight;
  final bool hideHeroCoverAndIcon;
  final VoidCallback onTapCircle;
  final VoidCallback onTapInfoArea;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final track = ref.watch(playbackProvider.select((s) => s.track));
    final isPlaying = ref.watch(playbackProvider.select((s) => s.isPlaying));
    final thumbPath = ref.watch(
      playbackProvider.select((s) => s.activeThumbCoverPath),
    );
    final l10n = ref.watch(windChimeL10nProvider);
    final accent = Theme.of(context).colorScheme.primary;

    final title = track?.title ?? l10n.unknownTrack;
    final artist = track != null
        ? l10n.localizeArtist(track.artistDisplay)
        : l10n.unknownArtist;

    // Inner diameter is 56×56 (inside the 1px outer border of the 58×58 capsule):
    // 3.0px progress ring directly hugs the 50×50 circular cover with strictly 0px air gap (Agile #1)!
    final Widget discCircle = GestureDetector(
      key: const ValueKey<String>('agile_mini_disc'),
      behavior: HitTestBehavior.opaque,
      onTap: onTapCircle,
      child: SizedBox(
        width: 56,
        height: 56,
        child: Stack(
          fit: StackFit.expand,
          children: [
            _AgileMiniDiscRing(accentColor: accent, isPlaying: isPlaying),
            Padding(
              padding: const EdgeInsets.all(3.0),
              child: Opacity(
                opacity: hideHeroCoverAndIcon ? 0.0 : 1.0,
                child: KeyedSubtree(
                  key: coverKey,
                  child: AgileCoverBox(
                    coverPath: thumbPath,
                    size: 50,
                    borderRadius: 25,
                    cacheWidth: 128,
                    placeholderIconSize: 20,
                    darkenOverlay: 0.28,
                  ),
                ),
              ),
            ),
            if (!hideHeroCoverAndIcon)
              Center(
                child: Icon(
                  isPlaying ? Icons.pause_rounded : Icons.play_arrow_rounded,
                  size: 22,
                  color: Colors.white,
                  shadows: const [
                    Shadow(
                      color: Color.fromRGBO(0, 0, 0, 0.55),
                      offset: Offset(0, 1),
                      blurRadius: 3,
                    ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );

    final Widget infoSection = Expanded(
      child: GestureDetector(
        key: const ValueKey<String>('agile_mini_disc_info'),
        behavior: HitTestBehavior.opaque,
        onTap: onTapInfoArea,
        child: Padding(
          padding: EdgeInsets.only(
            left: discOnRight ? 12 : 4,
            right: discOnRight ? 4 : 12,
          ),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                  color: AgileUiColors.text,
                ),
              ),
              const SizedBox(height: 1.5),
              Text(
                artist,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 10.5,
                  color: AgileUiColors.textSub,
                ),
              ),
            ],
          ),
        ),
      ),
    );

    return AnimatedContainer(
      duration: const Duration(milliseconds: 220),
      decoration: BoxDecoration(
        color: AgileUiColors.dockBg,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: AgileUiColors.line, width: 1.0),
        boxShadow: [
          const BoxShadow(
            color: Color.fromRGBO(0, 0, 0, 0.60),
            offset: Offset(0, 10),
            blurRadius: 30,
          ),
          if (isPlaying)
            BoxShadow(
              color: accent.withValues(alpha: 0.26),
              blurRadius: 16,
              spreadRadius: 0,
            ),
        ],
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(999),
        child: LayoutBuilder(
          builder: (context, box) {
            final showInfo = expanded && box.maxWidth >= 96.0;
            if (!showInfo) {
              return Center(child: discCircle);
            }
            return Row(
              children: discOnRight
                  ? <Widget>[infoSection, discCircle]
                  : <Widget>[discCircle, infoSection],
            );
          },
        ),
      ),
    );
  }
}

class _AgileMiniDiscRing extends ConsumerWidget {
  const _AgileMiniDiscRing({
    required this.accentColor,
    required this.isPlaying,
  });

  final Color accentColor;
  final bool isPlaying;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final pos = ref.watch(playbackPositionProvider);
    final fallbackDur = ref.watch(playbackProvider.select((s) => s.durationMs));
    final dur = pos.durationMs > 0 ? pos.durationMs : fallbackDur;
    final ratio = dur > 0 ? (pos.positionMs / dur).clamp(0.0, 1.0) : 0.0;

    return RepaintBoundary(
      child: CustomPaint(
        painter: _DiscProgressRingPainter(
          progress: ratio,
          accentColor: accentColor,
          isPlaying: isPlaying,
        ),
      ),
    );
  }
}

class _DiscProgressRingPainter extends CustomPainter {
  const _DiscProgressRingPainter({
    required this.progress,
    required this.accentColor,
    required this.isPlaying,
  });

  final double progress;
  final Color accentColor;
  final bool isPlaying;

  @override
  void paint(Canvas canvas, Size size) {
    // 3.0px stroke hugging the 52×52 cover inside 58×58 with strictly 0px air gap (Agile #1)!
    const strokeWidth = 3.0;
    final center = Offset(size.width * 0.5, size.height * 0.5);
    final radius = (size.shortestSide - strokeWidth) * 0.5;
    final rect = Rect.fromCircle(center: center, radius: radius);

    final trackPaint = Paint()
      ..color = Colors.white.withValues(alpha: isPlaying ? 0.16 : 0.12)
      ..style = PaintingStyle.stroke
      ..strokeWidth = strokeWidth;
    canvas.drawCircle(center, radius, trackPaint);

    if (progress > 0.001) {
      final arcPaint = Paint()
        ..color = accentColor
        ..style = PaintingStyle.stroke
        ..strokeWidth = strokeWidth
        ..strokeCap = StrokeCap.round;
      canvas.drawArc(
        rect,
        -math.pi * 0.5,
        math.pi * 2.0 * progress,
        false,
        arcPaint,
      );
    }
  }

  @override
  bool shouldRepaint(covariant _DiscProgressRingPainter oldDelegate) {
    return (oldDelegate.progress - progress).abs() > 0.002 ||
        oldDelegate.accentColor != accentColor ||
        oldDelegate.isPlaying != isPlaying;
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
