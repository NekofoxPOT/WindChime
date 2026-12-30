import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' show ImageFilter;

import 'package:flutter/physics.dart';
import 'package:flutter/scheduler.dart';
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
    with TickerProviderStateMixin {
  static const int _pageQueue = 0;
  static const int _pageLibrary = 1;
  static const int _pageSettings = 2;

  static const double _dockHeight = AgileDockMetrics.dockHeight;
  static const double _dockGap = AgileDockMetrics.dockGap;
  static const double _vinylRadPerSec = (2.0 * math.pi) / 24.0;
  static const double _ambientCyclesPerSec = 1.0 / 10.0;

  final GlobalKey _shellStackKey = GlobalKey();
  final GlobalKey _miniDiscCoverKey = GlobalKey();
  final GlobalKey _miniDiscCapsuleKey = GlobalKey();

  late final PageController _pageController;
  late final AnimationController _playerOverlayCtrl;
  late final AnimationController _dockExpandCtrl;
  late final AnimationController _discVertOffsetCtrl;
  late final AnimationController _discSwapOffsetCtrl;
  late final AnimationController _discPressScaleCtrl;
  late final AnimationController _ringRevealCtrl;

  // Persistent continuous phases shared across Dock <-> Player <-> Lyrics so
  // neither album rotation nor ambient glow ever resets on open/close!
  late final Ticker _vinylTicker;
  final ValueNotifier<double> _sharedVinylAngle = ValueNotifier<double>(0.0);
  Duration _lastVinylTick = Duration.zero;

  late final Ticker _ambientTicker;
  final ValueNotifier<double> _sharedAmbientPhase = ValueNotifier<double>(0.0);
  Duration _lastAmbientTick = Duration.zero;

  int _activeTrackPage = _pageQueue;
  bool _playerOpen = false;
  bool _playerMounted = false;
  bool _playerSettled = false;
  bool _closeHandedOff = false;
  bool _closeWillReExpand = false;
  bool _openedFromExpanded = false;
  int _overlayAnimSeq = 0;
  Rect? _discCoverRect;
  Rect? _discCapsuleRect;

  // Agile #6 + Phase 2 & 3 dock state machine
  bool _discOnRight = true;
  bool _discExpanded = false;
  bool _closeLandingAsCircle = false;
  bool _sideSwapAnimating = false;
  int _dockAnimSeq = 0;
  int _discVertAnimSeq = 0;
  int _discSwapAnimSeq = 0;
  int _discPressAnimSeq = 0;
  int? _discPressPointer;
  Offset? _discPressDownPos;
  Timer? _sideSwapAnimTimer;
  Timer? _postCloseExpandTimer;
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
  double _lastSwapScreenLeft = 0.0;

  double _titleSlotWidthFor(double totalW) =>
      AgileDockMetrics.titleSlotWidthFor(totalW);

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

    _vinylTicker = createTicker(_onVinylTick);
    _ambientTicker = createTicker(_onAmbientTick);

    _playerOverlayCtrl = AnimationController.unbounded(
      vsync: this,
      value: 0.0,
    )..addListener(_onOverlayCtrlTick);
    _dockExpandCtrl = AnimationController.unbounded(
      vsync: this,
      value: _discExpanded ? 1.0 : 0.0,
    );
    _discVertOffsetCtrl = AnimationController.unbounded(
      vsync: this,
      value: 0.0,
    );
    _discSwapOffsetCtrl = AnimationController.unbounded(
      vsync: this,
      value: 0.0,
    );
    _discPressScaleCtrl = AnimationController.unbounded(
      vsync: this,
      value: 1.0,
    );
    _ringRevealCtrl = AnimationController(
      vsync: this,
      duration: AgileUiMotion.ringRevealDuration,
      value: 1.0,
    );

    if (widget.autoStartEngine) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          unawaited(ref.read(engineControllerProvider).start());
        }
      });
    }
  }

  void _onVinylTick(Duration elapsed) {
    final dt = _lastVinylTick == Duration.zero
        ? (1.0 / 60.0)
        : ((elapsed - _lastVinylTick).inMicroseconds / 1000000.0).clamp(
            0.001,
            0.05,
          );
    _lastVinylTick = elapsed;
    _sharedVinylAngle.value =
        (_sharedVinylAngle.value + _vinylRadPerSec * dt) % (2.0 * math.pi);
  }

  void _onAmbientTick(Duration elapsed) {
    final dt = _lastAmbientTick == Duration.zero
        ? (1.0 / 60.0)
        : ((elapsed - _lastAmbientTick).inMicroseconds / 1000000.0).clamp(
            0.001,
            0.05,
          );
    _lastAmbientTick = elapsed;
    _sharedAmbientPhase.value =
        (_sharedAmbientPhase.value + _ambientCyclesPerSec * dt) % 1.0;
  }

  void _syncSharedTickers({
    required bool isPlaying,
    required bool pauseAmbientOnStop,
    required bool disableAnim,
  }) {
    final bool shouldSpinVinyl = isPlaying && !disableAnim;
    if (shouldSpinVinyl && !_vinylTicker.isActive) {
      _lastVinylTick = Duration.zero;
      _vinylTicker.start();
    } else if (!shouldSpinVinyl && _vinylTicker.isActive) {
      _vinylTicker.stop();
      _lastVinylTick = Duration.zero;
    }

    final bool shouldFlowAmbient =
        _playerMounted && (isPlaying || !pauseAmbientOnStop) && !disableAnim;
    if (shouldFlowAmbient && !_ambientTicker.isActive) {
      _lastAmbientTick = Duration.zero;
      _ambientTicker.start();
    } else if (!shouldFlowAmbient && _ambientTicker.isActive) {
      _ambientTicker.stop();
      _lastAmbientTick = Duration.zero;
    }
  }

  @override
  void dispose() {
    _sideSwapAnimTimer?.cancel();
    _postCloseExpandTimer?.cancel();
    _vinylTicker.dispose();
    _ambientTicker.dispose();
    _sharedVinylAngle.dispose();
    _sharedAmbientPhase.dispose();
    _pageController.dispose();
    _playerOverlayCtrl.removeListener(_onOverlayCtrlTick);
    _playerOverlayCtrl.dispose();
    _dockExpandCtrl.dispose();
    _discVertOffsetCtrl.dispose();
    _discSwapOffsetCtrl.dispose();
    _discPressScaleCtrl.dispose();
    _ringRevealCtrl.dispose();
    super.dispose();
  }

  double _rubberBand(double excess, {required double limit}) =>
      limit * (1.0 - math.exp(-excess * 2.2));

  void _animateDockExpand({required double target, required double velocity}) {
    final seq = ++_dockAnimSeq;
    final sim = SpringSimulation(
      AgileUiMotion.dockExpandSpring,
      _dockExpandCtrl.value,
      target,
      velocity,
      tolerance: AgileUiMotion.dockSpringTolerance,
    );
    unawaited(
      _dockExpandCtrl.animateWith(sim).whenComplete(() {
        if (!mounted || seq != _dockAnimSeq) return;
        _dockExpandCtrl.value = target;
      }),
    );
  }

  void _animateDiscVertReturn({double velocity = 0.0}) {
    final seq = ++_discVertAnimSeq;
    if (_discVertOffsetCtrl.value.abs() < 0.25 && velocity.abs() < 2.0) {
      _discVertOffsetCtrl.value = 0.0;
      return;
    }
    final sim = SpringSimulation(
      AgileUiMotion.dockVertReturnSpring,
      _discVertOffsetCtrl.value,
      0.0,
      velocity,
      tolerance: AgileUiMotion.dockOffsetTolerance,
    );
    unawaited(
      _discVertOffsetCtrl.animateWith(sim).whenComplete(() {
        if (!mounted || seq != _discVertAnimSeq) return;
        _discVertOffsetCtrl.value = 0.0;
      }),
    );
  }

  void _animateDiscSwapReturn({double velocity = 0.0}) {
    final seq = ++_discSwapAnimSeq;
    if (_discSwapOffsetCtrl.value.abs() < 0.25 && velocity.abs() < 2.0) {
      _discSwapOffsetCtrl.value = 0.0;
      return;
    }
    final sim = SpringSimulation(
      AgileUiMotion.dockSwapReturnSpring,
      _discSwapOffsetCtrl.value,
      0.0,
      velocity,
      tolerance: AgileUiMotion.dockOffsetTolerance,
    );
    unawaited(
      _discSwapOffsetCtrl.animateWith(sim).whenComplete(() {
        if (!mounted || seq != _discSwapAnimSeq) return;
        _discSwapOffsetCtrl.value = 0.0;
      }),
    );
  }

  void _pressDiscDown(PointerDownEvent e) {
    if (_playerOpen || _titleScrubActive || _discPressPointer != null) return;
    _discPressPointer = e.pointer;
    _discPressDownPos = e.position;
    final double target = (_discExpanded && !_closeLandingAsCircle)
        ? AgileUiMotion.discExpandedPressedScale
        : AgileUiMotion.discCirclePressedScale;
    _discPressAnimSeq++;
    unawaited(
      _discPressScaleCtrl.animateTo(
        target,
        duration: AgileUiMotion.discPressDownDuration,
        curve: Curves.easeOutCubic,
      ),
    );
  }

  void _handleDiscPointerMove(PointerMoveEvent e) {
    if (e.pointer != _discPressPointer) return;
    final origin = _discPressDownPos;
    if (origin != null && (e.position - origin).distance > 10.0) {
      _releaseDiscPress();
    }
  }

  void _releaseDiscPress({bool immediate = false}) {
    _discPressPointer = null;
    _discPressDownPos = null;
    final seq = ++_discPressAnimSeq;
    if (immediate) {
      _discPressScaleCtrl.stop();
      _discPressScaleCtrl.value = 1.0;
      return;
    }
    if ((_discPressScaleCtrl.value - 1.0).abs() < 0.001 &&
        _discPressScaleCtrl.velocity.abs() < 0.01) {
      _discPressScaleCtrl.value = 1.0;
      return;
    }
    final sim = SpringSimulation(
      AgileUiMotion.discPressReleaseSpring,
      _discPressScaleCtrl.value,
      1.0,
      0.0,
      tolerance: AgileUiMotion.discPressTolerance,
    );
    unawaited(
      _discPressScaleCtrl.animateWith(sim).whenComplete(() {
        if (!mounted || seq != _discPressAnimSeq) return;
        _discPressScaleCtrl.value = 1.0;
      }),
    );
  }

  void _triggerSideSwapGlide() {
    _sideSwapAnimTimer?.cancel();
    setState(() => _sideSwapAnimating = true);
    _sideSwapAnimTimer = Timer(AgileUiMotion.dockExpandDuration, () {
      if (mounted) {
        setState(() => _sideSwapAnimating = false);
      }
    });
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

  Rect? _measureRectFor(GlobalKey key) {
    final targetBox = key.currentContext?.findRenderObject() as RenderBox?;
    final stackBox =
        _shellStackKey.currentContext?.findRenderObject() as RenderBox?;
    if (targetBox == null ||
        stackBox == null ||
        !targetBox.hasSize ||
        !stackBox.hasSize) {
      return null;
    }
    final topLeft = targetBox.localToGlobal(Offset.zero, ancestor: stackBox);
    final bottomRight = targetBox.localToGlobal(
      targetBox.size.bottomRight(Offset.zero),
      ancestor: stackBox,
    );
    return Rect.fromPoints(topLeft, bottomRight);
  }

  void _onOverlayCtrlTick() {
    if (!mounted || _playerOpen || !_playerMounted || _closeHandedOff) {
      return;
    }
    if (_playerOverlayCtrl.value <= 0.002) {
      _triggerCloseTouchdownHandoff(_overlayAnimSeq);
    }
  }

  /// Hands off cleanly from `AgilePlayerOverlay` to the real dock capsule right at
  /// touchdown (`rawT <= 0.002`) so the Music Circle, `nav_pill`, and Resource Console
  /// rebound together as one single rigid body while the progress ring blooms in lockstep!
  void _triggerCloseTouchdownHandoff(int seq) {
    if (!mounted || seq != _overlayAnimSeq || _playerOpen || _closeHandedOff) {
      return;
    }
    final bool willReExpand = _closeWillReExpand;
    setState(() => _closeHandedOff = true);
    unawaited(_ringRevealCtrl.forward(from: 0.0));
    if (willReExpand && _discExpanded) {
      _postCloseExpandTimer?.cancel();
      _postCloseExpandTimer = Timer(const Duration(milliseconds: 180), () {
        if (!mounted ||
            seq != _overlayAnimSeq ||
            _playerOpen ||
            !_discExpanded) {
          return;
        }
        setState(() => _closeLandingAsCircle = false);
        WindChimeHaptics.tick();
        _animateDockExpand(target: 1.0, velocity: 1.4);
      });
    }
  }

  void _openPlayer() {
    if (_playerOpen) return;
    WindChimeHaptics.impact();
    _postCloseExpandTimer?.cancel();
    _discVertAnimSeq++;
    _discVertOffsetCtrl.stop();
    _discVertOffsetCtrl.value = 0.0;
    _discSwapAnimSeq++;
    _discSwapOffsetCtrl.stop();
    _discSwapOffsetCtrl.value = 0.0;
    final bool wasHoldingCircle = _closeLandingAsCircle;
    if (wasHoldingCircle) {
      _closeLandingAsCircle = false;
      _dockAnimSeq++;
      _dockExpandCtrl.stop();
      _dockExpandCtrl.value = _discExpanded ? 1.0 : 0.0;
    }
    _ringRevealCtrl.stop();
    _ringRevealCtrl.value = 1.0;

    final bool shellUnscaled = _playerOverlayCtrl.value.abs() < 0.05;
    final Rect? coverRect = shellUnscaled
        ? _measureRectFor(_miniDiscCoverKey)
        : null;
    final Rect? capsuleRect = shellUnscaled
        ? _measureRectFor(_miniDiscCapsuleKey)
        : null;
    // Reset press scale AFTER measuring the live pressed bounds so frame 0 opens
    // seamlessly from the pressed circle and dock lands back cleanly at 1.0x!
    _releaseDiscPress(immediate: true);
    final seq = ++_overlayAnimSeq;
    setState(() {
      if (coverRect != null) {
        _discCoverRect = coverRect;
      } else if (!shellUnscaled) {
        _discCoverRect = null;
      }
      if (capsuleRect != null) {
        _discCapsuleRect = capsuleRect;
      } else if (!shellUnscaled) {
        _discCapsuleRect = null;
      }
      _openedFromExpanded = _discExpanded && !wasHoldingCircle;
      _closeHandedOff = false;
      _closeWillReExpand = false;
      _playerOpen = true;
      _playerMounted = true;
      _playerSettled = false;
    });
    final sim = SpringSimulation(
      AgileUiMotion.playerOpenSpring,
      _playerOverlayCtrl.value,
      1.0,
      _playerOverlayCtrl.velocity,
      tolerance: AgileUiMotion.playerSpringTolerance,
    );
    unawaited(
      _playerOverlayCtrl.animateWith(sim).whenComplete(() {
        if (!mounted || seq != _overlayAnimSeq || !_playerOpen) return;
        _playerOverlayCtrl.value = 1.0;
        setState(() => _playerSettled = true);
      }),
    );
  }

  bool _closePlayer() {
    if (!_playerOpen) return false;
    WindChimeHaptics.impact();
    _postCloseExpandTimer?.cancel();
    // Do NOT measure _miniDiscCoverKey while the shell is scaled down (0.88);
    // AgilePlayerOverlay closes directly onto unscaled AgileDockMetrics.circleCoverRect.
    final bool willReExpand = _discExpanded;
    final seq = ++_overlayAnimSeq;
    if (willReExpand) {
      _dockAnimSeq++;
      _dockExpandCtrl.stop();
      _dockExpandCtrl.value = 0.0;
    }
    _ringRevealCtrl.stop();
    _ringRevealCtrl.value = 0.0;
    setState(() {
      _closeLandingAsCircle = willReExpand;
      _closeWillReExpand = willReExpand;
      _closeHandedOff = false;
      _playerOpen = false;
      _playerSettled = false;
    });
    final sim = SpringSimulation(
      AgileUiMotion.playerCloseSpring,
      _playerOverlayCtrl.value,
      0.0,
      _playerOverlayCtrl.velocity,
      tolerance: AgileUiMotion.playerSpringTolerance,
    );
    unawaited(
      _playerOverlayCtrl.animateWith(sim).whenComplete(() {
        if (!mounted || seq != _overlayAnimSeq || _playerOpen) return;
        if (!_closeHandedOff) {
          _triggerCloseTouchdownHandoff(seq);
        }
        _playerOverlayCtrl.value = 0.0;
        // Intentionally preserve playerLyricsVisible so reopening returns to Lyrics Mode!
        setState(() {
          _playerMounted = false;
          _closeHandedOff = false;
        });
      }),
    );
    return true;
  }

  /// Hierarchical Back handler matching `angle_ui/js/app.js:97-125`.
  bool _handleBack() {
    final nav = ref.read(shellNavigationProvider);
    final navNotifier = ref.read(shellNavigationProvider.notifier);

    // Lyrics Mode Back behaves identically to Default Mode: shrink straight to dock!
    if (_playerOpen) {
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
    _releaseDiscPress();
    _postCloseExpandTimer?.cancel();
    if (_closeLandingAsCircle) {
      _closeLandingAsCircle = false;
      _dockExpandCtrl.value = _discExpanded ? 1.0 : 0.0;
    }
    _dockAnimSeq++;
    _dockExpandCtrl.stop();
    _discVertAnimSeq++;
    _discVertOffsetCtrl.stop();
    _discSwapAnimSeq++;
    _discSwapOffsetCtrl.stop();
    _ringRevealCtrl.value = 1.0;
    _dragAxis = _DiscDragAxis.none;
    _dragAccumX = 0.0;
    _dragAccumY = 0.0;
    _expandTickFired = false;
    _verticalTickFired = false;
    _inSwapMode = false;
    _liveTargetRight = _discOnRight;
    _liveTargetExpanded = _discExpanded;
    _swapEngageInwardDx = 0.0;
    _lastSwapScreenLeft = 0.0;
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
      if (_dragAxis == _DiscDragAxis.horizontal &&
          _discVertOffsetCtrl.value.abs() > 0.25) {
        _animateDiscVertReturn();
      } else if (_dragAxis == _DiscDragAxis.vertical &&
          _discSwapOffsetCtrl.value.abs() > 0.25) {
        _animateDiscSwapReturn();
      }
    }

    if (_dragAxis == _DiscDragAxis.vertical) {
      final double absY = _dragAccumY.abs();
      final double signY = _dragAccumY >= 0.0 ? 1.0 : -1.0;
      _discVertOffsetCtrl.value =
          signY * _rubberBand(absY / 68.0, limit: 20.0);
      if (!_verticalTickFired && absY >= 28.0) {
        _verticalTickFired = true;
        WindChimeHaptics.tick();
      } else if (_verticalTickFired && absY < 22.0) {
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
      } else if (!_discExpanded && inwardDx > titleW + 2.0) {
        _inSwapMode = true;
        _swapEngageInwardDx = titleW + 2.0;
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
        if (inwardDx < _swapEngageInwardDx - 4.0) {
          _inSwapMode = false;
          _discSwapOffsetCtrl.value = 0.0;
        }
      }

      if (_inSwapMode) {
        final double clampedLeft = rawLeft.clamp(
          0.0,
          math.max(0.0, dockWidth - expW),
        );
        final double liveDiscLeft = _liveTargetExpanded
            ? clampedLeft
            : (_liveTargetRight ? (dockWidth - _dockHeight) : 0.0);
        final double originRestLeft = _discOnRight ? (dockWidth - expW) : 0.0;
        _lastSwapScreenLeft = liveDiscLeft;
        _discSwapOffsetCtrl.value = liveDiscLeft - originRestLeft;
        _dockExpandCtrl.value = _liveTargetExpanded ? 1.0 : 0.0;
        setState(() {});
        return;
      }
    }

    _discSwapOffsetCtrl.value = 0.0;
    final double baseP = _discExpanded ? 1.0 : 0.0;
    final double rawP = baseP + (inwardDx / titleW);
    final double rubberP;
    if (rawP > 1.0) {
      rubberP = 1.0 + _rubberBand(rawP - 1.0, limit: 0.22);
    } else if (rawP < 0.0) {
      rubberP = -_rubberBand(-rawP, limit: 0.18);
    } else {
      rubberP = rawP;
    }
    _dockExpandCtrl.value = rubberP;

    final bool pastThreshold =
        (!_discExpanded && inwardDx >= 28.0) ||
        (_discExpanded && inwardDx <= -28.0);
    final bool backBelowThreshold =
        (!_discExpanded && inwardDx < 20.0) ||
        (_discExpanded && inwardDx > -20.0);
    if (!_expandTickFired && pastThreshold) {
      _expandTickFired = true;
      WindChimeHaptics.tick();
    } else if (_expandTickFired && backBelowThreshold) {
      _expandTickFired = false;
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
    final double swapScreenLeft = _lastSwapScreenLeft;

    setState(() {
      _dragAxis = _DiscDragAxis.none;
      _dragAccumX = 0.0;
      _dragAccumY = 0.0;
      _inSwapMode = false;
    });

    if (axis == _DiscDragAxis.none) {
      _animateDiscVertReturn();
      _animateDiscSwapReturn();
      return;
    }

    if (axis == _DiscDragAxis.vertical) {
      // Smooth elastic spring return back to resting vertical baseline (zero 0ms snap!)
      _animateDiscVertReturn(velocity: (vy * 0.20).clamp(-240.0, 240.0));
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
      final double titleW = _titleSlotWidthFor(dockWidth);
      final double expW = _dockHeight + titleW;
      final double inwardDx = _discOnRight ? -dx : dx;
      final double inwardVx = _discOnRight ? -vx : vx;

      // 1. 100%-WYSIWYG commit from continuous glide swap mode (zero teleport!)
      if (wasSwap) {
        if (targetRight != _discOnRight) {
          final double newDiscW = targetExpanded ? expW : _dockHeight;
          final double newRestLeft = targetRight
              ? (dockWidth - newDiscW)
              : 0.0;
          WindChimeHaptics.impact();
          _triggerSideSwapGlide();
          _discSwapOffsetCtrl.value = swapScreenLeft - newRestLeft;
          setState(() {
            _discOnRight = targetRight;
            _discExpanded = targetExpanded;
          });
          _animateDiscSwapReturn(velocity: vx.clamp(-1400.0, 1400.0));
          _animateDockExpand(
            target: targetExpanded ? 1.0 : 0.0,
            velocity: targetExpanded ? 1.8 : -1.8,
          );
        } else {
          // Pulled partway across on origin side -> spring smoothly back to origin edge!
          final bool didExpand = !_discExpanded;
          if (didExpand) {
            WindChimeHaptics.impact();
          }
          final double vNorm = (inwardVx / titleW).clamp(-7.5, 7.5);
          setState(() => _discExpanded = true);
          _animateDiscSwapReturn(velocity: vx.clamp(-1400.0, 1400.0));
          _animateDockExpand(
            target: 1.0,
            velocity: didExpand
                ? math.max(vNorm, 2.2)
                : (vNorm.abs() >= 1.5 ? vNorm : 0.0),
          );
        }
        return;
      }

      // 2. Fast cross-dock flick fallback (commits Expanded unless pushed past far edge)
      final double swapThreshold = (dockWidth * 0.42).clamp(136.0, 204.0);
      if (inwardDx >= swapThreshold ||
          (inwardDx >= 88.0 && inwardVx >= 680.0)) {
        final double baseEngage = _discExpanded ? 6.0 : (titleW + 2.0);
        final double travel = inwardDx - (engageDx > 0 ? engageDx : baseEngage);
        final double rawLeft = _discOnRight
            ? (dockWidth - expW - travel)
            : travel;
        final bool nextRight = !_discOnRight;
        final double overPush = nextRight
            ? ((rawLeft + expW) - dockWidth)
            : (-rawLeft);
        final bool pushedToEdge = overPush >= 16.0;
        final double newDiscW = pushedToEdge ? _dockHeight : expW;
        final double newRestLeft = nextRight ? (dockWidth - newDiscW) : 0.0;
        final double curLiveW = (_dockHeight + titleW * _dockExpandCtrl.value)
            .clamp(_dockHeight, expW);
        final double curLeft = _discOnRight ? (dockWidth - curLiveW) : 0.0;
        WindChimeHaptics.impact();
        _triggerSideSwapGlide();
        _discSwapOffsetCtrl.value = curLeft - newRestLeft;
        setState(() {
          _discOnRight = nextRight;
          _discExpanded = !pushedToEdge;
        });
        _animateDiscSwapReturn(velocity: vx.clamp(-1400.0, 1400.0));
        _animateDockExpand(target: pushedToEdge ? 0.0 : 1.0, velocity: 0.0);
        return;
      }

      // 3. In-place expand / collapse with velocity-preserving spring rebound + crisp haptic
      bool nextExpanded = _discExpanded;
      if (!_discExpanded) {
        if (inwardDx >= 28.0 || (inwardDx >= 16.0 && inwardVx >= 320.0)) {
          WindChimeHaptics.impact();
          nextExpanded = true;
        }
      } else {
        if (inwardDx <= -26.0 || (inwardDx <= -14.0 && inwardVx <= -300.0)) {
          WindChimeHaptics.impact();
          nextExpanded = false;
        }
      }

      final double vNorm = (inwardVx / titleW).clamp(-7.5, 7.5);
      final double effectiveVel;
      if (nextExpanded != _discExpanded) {
        effectiveVel = nextExpanded
            ? math.max(vNorm, 2.2)
            : math.min(vNorm, -2.2);
      } else {
        effectiveVel = vNorm * 0.65;
      }
      setState(() => _discExpanded = nextExpanded);
      _animateDiscSwapReturn();
      _animateDockExpand(
        target: nextExpanded ? 1.0 : 0.0,
        velocity: effectiveVel,
      );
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
    _animateDiscVertReturn();
    _animateDiscSwapReturn();
    _animateDockExpand(target: _discExpanded ? 1.0 : 0.0, velocity: 0.0);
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
    final isPlaying = ref.watch(playbackProvider.select((s) => s.isPlaying));
    final pauseAmbientOnStop = ref.watch(
      uiPrefsProvider.select((s) => s.agilePauseAmbientOnStop),
    );
    final disableAnim = MediaQuery.disableAnimationsOf(context);
    final bottomInset = MediaQuery.paddingOf(context).bottom;

    _syncSharedTickers(
      isPlaying: isPlaying,
      pauseAmbientOnStop: pauseAmbientOnStop,
      disableAnim: disableAnim,
    );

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
              // Main Shell recedes deeply (0.88x) with full-bleed creamy Gaussian blur
              // (24px) behind the Player overlay, and rebounds smoothly as ONE body
              // with the Music Circle (+0.7%) on close touchdown!
              AnimatedBuilder(
                animation: _playerOverlayCtrl,
                builder: (context, child) {
                  final double rawT = _playerOverlayCtrl.value;
                  final double t = rawT.clamp(0.0, 1.0);
                  // Continuous C1 linear slope across rawT == 0 (no abrupt velocity kink!):
                  // rawT = 1.0 -> 0.880 (deep recede), rawT = -0.058 -> 1.007 (refined rebound).
                  final double scale = (1.0 - 0.12 * rawT).clamp(0.865, 1.012);
                  final double blurT = Curves.easeOut.transform(t);
                  final double sigma = 24.0 * blurT;
                  final double dimAlpha = 0.48 * blurT;
                  final bool enableBlur = !_playerSettled && sigma > 0.05;
                  return ColoredBox(
                    color: AgileUiColors.bg,
                    child: ImageFiltered(
                      enabled: enableBlur,
                      imageFilter: ImageFilter.blur(
                        sigmaX: sigma,
                        sigmaY: sigma,
                        tileMode: TileMode.clamp,
                      ),
                      child: Stack(
                        fit: StackFit.expand,
                        children: [
                          const ColoredBox(color: AgileUiColors.bg),
                          Transform.scale(
                            scale: scale,
                            alignment: Alignment.center,
                            child: child!,
                          ),
                          if (dimAlpha > 0.005)
                            IgnorePointer(
                              child: ColoredBox(
                                color: Color.fromRGBO(0, 0, 0, dimAlpha),
                              ),
                            ),
                        ],
                      ),
                    ),
                  );
                },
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
                    left: AgileDockMetrics.horizontalMargin,
                    right: AgileDockMetrics.horizontalMargin,
                    bottom: bottomInset + AgileDockMetrics.dockBottomPadding,
                    child: Center(
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(
                          maxWidth: AgileDockMetrics.maxDockWidth,
                        ),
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
                              final bool inSwap = draggingH && _inSwapMode;
                              final double inwardDx = draggingH
                                  ? (_discOnRight
                                        ? -_dragAccumX
                                        : _dragAccumX)
                                  : 0.0;

                              return AnimatedBuilder(
                                animation: Listenable.merge([
                                  _dockExpandCtrl,
                                  _discVertOffsetCtrl,
                                  _discSwapOffsetCtrl,
                                ]),
                                builder: (context, _) {
                                  final bool effectiveDiscOnRight;
                                  final bool effectiveExpanded;
                                  final double liveDiscW;
                                  final double discLeft;
                                  final double navW;
                                  final double navLeft;
                                  double discScaleX = 1.0;
                                  double discScaleY = 1.0;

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
                                            math.max(
                                              0.0,
                                              totalW - expandedDiscW,
                                            ),
                                          )
                                        : (_liveTargetRight
                                              ? (totalW - _dockHeight)
                                              : 0.0);
                                    navW = math.max(
                                      116.0,
                                      totalW - liveDiscW - _dockGap,
                                    );
                                    navLeft = _liveTargetRight
                                        ? 0.0
                                        : (liveDiscW + _dockGap);
                                  } else {
                                    effectiveDiscOnRight = _discOnRight;
                                    final double p = _dockExpandCtrl.value;
                                    final double swapOff =
                                        _discSwapOffsetCtrl.value;
                                    if (p >= 0.0) {
                                      liveDiscW =
                                          (_dockHeight + titleSlotW * p).clamp(
                                            _dockHeight,
                                            math.max(
                                              _dockHeight,
                                              totalW - 116.0 - _dockGap,
                                            ),
                                          );
                                      final double baseDiscLeft = _discOnRight
                                          ? (totalW - liveDiscW)
                                          : 0.0;
                                      final double rawDiscLeft =
                                          baseDiscLeft + swapOff;
                                      final double maxAllowed = math.max(
                                        0.0,
                                        totalW - liveDiscW,
                                      );
                                      if (rawDiscLeft < 0.0) {
                                        final double edgeOver = (-rawDiscLeft)
                                            .clamp(0.0, 18.0);
                                        discLeft = -edgeOver * 0.35;
                                        discScaleX =
                                            1.0 - (edgeOver / 18.0) * 0.09;
                                        discScaleY =
                                            1.0 + (edgeOver / 18.0) * 0.045;
                                      } else if (rawDiscLeft > maxAllowed) {
                                        final double edgeOver =
                                            (rawDiscLeft - maxAllowed).clamp(
                                              0.0,
                                              18.0,
                                            );
                                        discLeft =
                                            maxAllowed + edgeOver * 0.35;
                                        discScaleX =
                                            1.0 - (edgeOver / 18.0) * 0.09;
                                        discScaleY =
                                            1.0 + (edgeOver / 18.0) * 0.045;
                                      } else {
                                        discLeft = rawDiscLeft;
                                      }
                                      navW = math.max(
                                        116.0,
                                        totalW - liveDiscW - _dockGap,
                                      );
                                      navLeft = _discOnRight
                                          ? 0.0
                                          : (liveDiscW + _dockGap);
                                    } else {
                                      // Tangible edge squash/nudge rebound when collapsing past Circle Mode!
                                      final double bounce = (-p).clamp(
                                        0.0,
                                        0.28,
                                      );
                                      final double nudge = bounce * 26.0;
                                      liveDiscW = _dockHeight;
                                      discLeft = _discOnRight
                                          ? (totalW - _dockHeight + nudge)
                                          : (-nudge);
                                      navW = math.max(
                                        116.0,
                                        totalW -
                                            _dockHeight -
                                            _dockGap +
                                            nudge * 0.85,
                                      );
                                      navLeft = _discOnRight
                                          ? 0.0
                                          : (_dockHeight +
                                                _dockGap -
                                                nudge * 0.85);
                                      discScaleX = 1.0 - bounce * 0.18;
                                      discScaleY = 1.0 + bounce * 0.09;
                                    }
                                    effectiveExpanded = draggingH
                                        ? (p > 0.22)
                                        : (_discExpanded &&
                                              !_closeLandingAsCircle &&
                                              p > 0.22);
                                  }

                                  final double verticalOffset =
                                      _discVertOffsetCtrl.value;

                                  final bool compactNavIcons =
                                      effectiveExpanded || navW < 268.0;

                                  final Duration discDur =
                                      (inSwap && !_liveTargetExpanded)
                                      ? const Duration(milliseconds: 220)
                                      : Duration.zero;
                                  final Duration navDur =
                                      (inSwap || _sideSwapAnimating)
                                      ? AgileUiMotion.dockExpandDuration
                                      : Duration.zero;
                                  const Curve layoutCurve =
                                      AgileUiMotion.dockExpandCurve;
                                  final double swapScale =
                                      (inSwap && _liveTargetExpanded)
                                      ? 1.03
                                      : 1.0;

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
                                              borderRadius:
                                                  BorderRadius.circular(999),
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
                                            child: LayoutBuilder(
                                              builder: (context, pillBox) {
                                                final double innerW =
                                                    pillBox.maxWidth;
                                                final double slotW = math.max(
                                                  1.0,
                                                  (innerW - 8.0) / 3.0,
                                                );
                                                return Stack(
                                                  clipBehavior: Clip.none,
                                                  children: [
                                                    // Single shared sliding liquid highlight capsule (一镜到底)
                                                    AnimatedBuilder(
                                                      animation:
                                                          _pageController,
                                                      builder: (context, _) {
                                                        final double rawPage =
                                                            (_pageController
                                                                    .hasClients &&
                                                                _pageController
                                                                    .position
                                                                    .hasContentDimensions)
                                                            ? (_pageController
                                                                      .page ??
                                                                  _activeTrackPage
                                                                      .toDouble())
                                                            : _activeTrackPage
                                                                  .toDouble();
                                                        final double frac =
                                                            (rawPage -
                                                                    rawPage
                                                                        .floor())
                                                                .clamp(
                                                                  0.0,
                                                                  1.0,
                                                                );
                                                        final double stretch =
                                                            1.0 +
                                                            0.14 *
                                                                math.sin(
                                                                  frac *
                                                                      math.pi,
                                                                );
                                                        final double pillW =
                                                            (slotW * stretch)
                                                                .clamp(
                                                                  slotW,
                                                                  innerW,
                                                                );
                                                        final double centerX =
                                                            rawPage *
                                                                (slotW + 4.0) +
                                                            slotW * 0.5;
                                                        final double left =
                                                            (centerX -
                                                                    pillW * 0.5)
                                                                .clamp(
                                                                  0.0,
                                                                  math.max(
                                                                    0.0,
                                                                    innerW -
                                                                        pillW,
                                                                  ),
                                                                );
                                                        return Positioned(
                                                          left: left,
                                                          top: 0,
                                                          bottom: 0,
                                                          width: pillW,
                                                          child: IgnorePointer(
                                                            child: DecoratedBox(
                                                              key: const ValueKey<
                                                                String
                                                              >(
                                                                'agile_nav_active_pill',
                                                              ),
                                                              decoration: BoxDecoration(
                                                                borderRadius:
                                                                    BorderRadius.circular(
                                                                      999,
                                                                    ),
                                                                color: AgileUiColors
                                                                    .surfaceActive,
                                                              ),
                                                            ),
                                                          ),
                                                        );
                                                      },
                                                    ),
                                                    Row(
                                                      children: [
                                                        _AgilePillTab(
                                                          label: l10n
                                                              .playlistHeaderTitle,
                                                          icon: Icons
                                                              .queue_music_rounded,
                                                          compact:
                                                              compactNavIcons,
                                                          active:
                                                              _activeTrackPage ==
                                                              _pageQueue,
                                                          onTap: () {
                                                            WindChimeHaptics.tap();
                                                            _switchTrackPage(
                                                              _pageQueue,
                                                            );
                                                          },
                                                        ),
                                                        const SizedBox(
                                                          width: 4,
                                                        ),
                                                        _AgilePillTab(
                                                          label: l10n
                                                              .libraryHeaderTitle,
                                                          icon: Icons
                                                              .folder_rounded,
                                                          compact:
                                                              compactNavIcons,
                                                          active:
                                                              _activeTrackPage ==
                                                              _pageLibrary,
                                                          onTap: () {
                                                            WindChimeHaptics.tap();
                                                            _switchTrackPage(
                                                              _pageLibrary,
                                                            );
                                                          },
                                                        ),
                                                        const SizedBox(
                                                          width: 4,
                                                        ),
                                                        _AgilePillTab(
                                                          label: l10n
                                                              .settingsTitle,
                                                          icon: Icons
                                                              .settings_rounded,
                                                          compact:
                                                              compactNavIcons,
                                                          active:
                                                              _activeTrackPage ==
                                                              _pageSettings,
                                                          onTap: () {
                                                            WindChimeHaptics.tap();
                                                            _switchTrackPage(
                                                              _pageSettings,
                                                            );
                                                          },
                                                        ),
                                                      ],
                                                    ),
                                                  ],
                                                );
                                              },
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
                                          child: Listener(
                                            behavior: HitTestBehavior.translucent,
                                            onPointerDown: _pressDiscDown,
                                            onPointerMove:
                                                _handleDiscPointerMove,
                                            onPointerUp: (e) {
                                              if (e.pointer ==
                                                  _discPressPointer) {
                                                _releaseDiscPress();
                                              }
                                            },
                                            onPointerCancel: (e) {
                                              if (e.pointer ==
                                                  _discPressPointer) {
                                                _releaseDiscPress();
                                              }
                                            },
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
                                                builder: (context, _) {
                                                  final bool hideDockCapsule =
                                                      _playerMounted &&
                                                      !_closeHandedOff;
                                                  return Opacity(
                                                    opacity: hideDockCapsule
                                                        ? 0.0
                                                        : 1.0,
                                                    child: AnimatedBuilder(
                                                      animation:
                                                          _discPressScaleCtrl,
                                                      builder: (context, child) {
                                                        final double pressScale =
                                                            _discPressScaleCtrl
                                                                .value
                                                                .clamp(
                                                                  0.84,
                                                                  1.06,
                                                                );
                                                        return Transform(
                                                          alignment:
                                                              Alignment.center,
                                                          transform:
                                                              Matrix4.diagonal3Values(
                                                                discScaleX *
                                                                    pressScale,
                                                                discScaleY *
                                                                    pressScale,
                                                                1.0,
                                                              ),
                                                          child: child,
                                                        );
                                                      },
                                                      child: AnimatedScale(
                                                        scale: swapScale,
                                                        duration: const Duration(
                                                          milliseconds: 160,
                                                        ),
                                                        curve:
                                                            Curves.easeOutCubic,
                                                        child: AgileMiniDiscCapsule(
                                                          coverKey:
                                                              _miniDiscCoverKey,
                                                          capsuleKey:
                                                              _miniDiscCapsuleKey,
                                                          vinylAngle:
                                                              _sharedVinylAngle,
                                                          expanded:
                                                              effectiveExpanded,
                                                          showPlayPauseIcon:
                                                              effectiveExpanded,
                                                          discOnRight:
                                                              effectiveDiscOnRight,
                                                          hideHeroCoverAndIcon:
                                                              hideDockCapsule,
                                                          ringRevealAnimation:
                                                              _ringRevealCtrl,
                                                          slideDirectionHint:
                                                              _verticalSlideDir,
                                                          onTitleScrubActiveChanged: (
                                                            active,
                                                          ) {
                                                            if (active) {
                                                              _releaseDiscPress();
                                                            }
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
                                                                  _dragAccumX =
                                                                      0.0;
                                                                  _dragAccumY =
                                                                      0.0;
                                                                  _inSwapMode =
                                                                      false;
                                                                }
                                                              });
                                                            }
                                                          },
                                                          onTapCircle: () {
                                                            if (_discExpanded &&
                                                                !_closeLandingAsCircle) {
                                                              // Detail Mode: tapping circle toggles Play/Pause!
                                                              WindChimeHaptics.impact();
                                                              unawaited(
                                                                rust_pb
                                                                    .togglePlayPause(),
                                                              );
                                                            } else {
                                                              // Circle Mode: short tap opens Player (一镜到底)!
                                                              _openPlayer();
                                                            }
                                                          },
                                                          onLongPressCircle:
                                                              (!_discExpanded ||
                                                                  _closeLandingAsCircle)
                                                              ? () {
                                                                  // Circle Mode: long press toggles Play/Pause!
                                                                  _releaseDiscPress();
                                                                  WindChimeHaptics.impact();
                                                                  unawaited(
                                                                    rust_pb
                                                                        .togglePlayPause(),
                                                                  );
                                                                }
                                                              : null,
                                                          onTapInfoArea:
                                                              _openPlayer,
                                                        ),
                                                      ),
                                                    ),
                                                  );
                                                },
                                              ),
                                            ),
                                          ),
                                        ),
                                      ],
                                    ),
                                  );
                                },
                              );
                            },
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),

              // Layer 4: Seamless Music-Circle Mask Expanding Fullscreen Player Overlay
              if (_playerMounted && !_closeHandedOff)
                Positioned.fill(
                  child: IgnorePointer(
                    ignoring: !_playerOpen,
                    child: AgilePlayerOverlay(
                      animation: _playerOverlayCtrl,
                      isOpen: _playerOpen,
                      isSettled: _playerSettled,
                      openedFromExpanded: _openedFromExpanded,
                      sourceCoverRect: _discCoverRect,
                      sourceCapsuleRect: _discCapsuleRect,
                      vinylAngle: _sharedVinylAngle,
                      ambientPhase: _sharedAmbientPhase,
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
      child: AgileSpringPress(
        pressedScale: 0.91,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onTap,
          child: SizedBox(
            height: 46,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4),
              child: Center(
                child: AnimatedScale(
                  scale: active ? 1.04 : 0.96,
                  duration: const Duration(milliseconds: 240),
                  curve: AgileUiMotion.springSnap,
                  child: AnimatedSwitcher(
                    duration: const Duration(milliseconds: 190),
                    switchInCurve: Curves.linear,
                    switchOutCurve: Curves.linear,
                    transitionBuilder: (child, anim) {
                      final isIncoming =
                          child.key ==
                          ValueKey<String>(
                            compact
                                ? 'agile_tab_icon_$label'
                                : 'agile_tab_text_$label',
                          );
                      final fade = CurvedAnimation(
                        parent: anim,
                        curve: isIncoming
                            ? const Interval(0.42, 1.0, curve: Curves.easeOut)
                            : const Interval(0.55, 1.0, curve: Curves.easeIn),
                      );
                      final scale = CurvedAnimation(
                        parent: anim,
                        curve: isIncoming
                            ? const Interval(
                                0.42,
                                1.0,
                                curve: Curves.easeOutBack,
                              )
                            : const Interval(0.55, 1.0, curve: Curves.easeIn),
                      );
                      return FadeTransition(
                        opacity: fade,
                        child: ScaleTransition(
                          scale: Tween<double>(
                            begin: 0.84,
                            end: 1.0,
                          ).animate(scale),
                          child: child,
                        ),
                      );
                    },
                    child: compact
                        ? Icon(
                            icon,
                            key: ValueKey<String>('agile_tab_icon_$label'),
                            size: 20,
                            color: active
                                ? AgileUiColors.text
                                : AgileUiColors.textSub,
                          )
                        : Text(
                            label,
                            key: ValueKey<String>('agile_tab_text_$label'),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 13,
                              fontWeight: active
                                  ? FontWeight.w600
                                  : FontWeight.w500,
                              color: active
                                  ? AgileUiColors.text
                                  : AgileUiColors.textSub,
                            ),
                          ),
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
          duration: const Duration(milliseconds: 280),
          curve: AgileUiMotion.springOvershoot,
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
