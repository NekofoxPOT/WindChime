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
import 'package:windchime/ui/agile_ui/agile_ui_theme.dart';
import 'package:windchime/ui/agile_ui/pages/agile_library_page.dart';
import 'package:windchime/ui/agile_ui/pages/agile_player_overlay.dart';
import 'package:windchime/ui/agile_ui/pages/agile_queue_page.dart';
import 'package:windchime/ui/agile_ui/pages/agile_settings_page.dart';

/// Root Shell for `agile_ui` (灵动), faithfully adapted from `angle_ui`:
///
/// - Horizontal sliding `.page_track` (`320ms cubic-bezier(0.175, 0.885, 0.32, 1.075)`):
///   `0: 播放列表 (Queue)` | `1: 文件浏览 (Library, default)` | `2: 设置 (Settings)`.
/// - Floating split bottom `.taskbar`:
///   - Left `.nav_pill` (`#141414`, `h: 58`, 3 pill destinations)
///   - Right `.mini_disc` (`58×58` circle with isolated 5Hz conic progress ring + cover + play/pause)
/// - Tapping `.mini_disc` or playing a song blooms the fullscreen [AgilePlayerOverlay]
///   directly out of `.mini_disc`'s exact center (`420ms cubic-bezier(0.22, 0.61, 0.36, 1)`).
class WindChimeAgileShellPage extends ConsumerStatefulWidget {
  const WindChimeAgileShellPage({super.key, this.autoStartEngine = true});

  final bool autoStartEngine;

  @override
  ConsumerState<WindChimeAgileShellPage> createState() =>
      _WindChimeAgileShellPageState();
}

class _WindChimeAgileShellPageState
    extends ConsumerState<WindChimeAgileShellPage>
    with SingleTickerProviderStateMixin {
  static const int _pageQueue = 0;
  static const int _pageLibrary = 1;
  static const int _pageSettings = 2;

  final GlobalKey _shellStackKey = GlobalKey();
  final GlobalKey _miniDiscKey = GlobalKey();

  late final PageController _pageController;
  late final AnimationController _playerOverlayCtrl;

  int _activeTrackPage = _pageLibrary;
  bool _playerOpen = false;
  bool _playerMounted = false;
  Offset? _discOriginCenter;

  @override
  void initState() {
    super.initState();
    // Map shared shell page cleanly when switching into agile_ui from Settings or Queue!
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
    // Keep shared ShellNavigationState synced so theme switches preserve context
    final mapped = switch (clamped) {
      _pageQueue => ShellPageIndex.queue,
      _pageSettings => ShellPageIndex.settings,
      _ => ShellPageIndex.library,
    };
    ref.read(shellNavigationProvider.notifier).setPage(mapped);
  }

  Offset? _measureMiniDiscCenter() {
    final discBox =
        _miniDiscKey.currentContext?.findRenderObject() as RenderBox?;
    final stackBox =
        _shellStackKey.currentContext?.findRenderObject() as RenderBox?;
    if (discBox == null ||
        stackBox == null ||
        !discBox.hasSize ||
        !stackBox.hasSize) {
      return null;
    }
    final topLeft = discBox.localToGlobal(Offset.zero, ancestor: stackBox);
    return topLeft + Offset(discBox.size.width * 0.5, discBox.size.height * 0.5);
  }

  void _openPlayer() {
    if (_playerOpen) return;
    WindChimeHaptics.tap();
    final origin = _measureMiniDiscCenter();
    setState(() {
      _discOriginCenter = origin;
      _playerOpen = true;
      _playerMounted = true;
    });
    _playerOverlayCtrl.forward();
  }

  bool _closePlayer() {
    if (!_playerOpen) return false;
    final origin = _measureMiniDiscCenter();
    setState(() {
      if (origin != null) _discOriginCenter = origin;
      _playerOpen = false;
    });
    // Also exit lyrics back to cover cleanly on dismiss if open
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

    // 1. Inside Player overlay: lyrics -> cover, then collapse overlay back to mini_disc
    if (_playerOpen) {
      if (nav.playerLyricsVisible) {
        navNotifier.setPlayerLyricsVisible(false);
        return true;
      }
      _closePlayer();
      return true;
    }

    // 2. Settings sub-page -> Settings root
    if (_activeTrackPage == _pageSettings &&
        nav.settingsSubPage != SettingsSubPage.root) {
      navNotifier.openSettingsSubPage(SettingsSubPage.root);
      return true;
    }

    // 3. Library search or group/folder drill-down -> pop one level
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

    // 4. Non-default pages step back to File Browser (root); File Browser backgrounds app
    if (_activeTrackPage != _pageLibrary) {
      _switchTrackPage(_pageLibrary);
      return true;
    }
    return false;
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
                  AgileQueuePage(
                    onOpenPlayer: _openPlayer,
                  ),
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

              // Layer 2: Exact `#app::after` bottom pure-black fade veil preventing list peek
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

              // Layer 3: Signature Split Floating Bottom Taskbar (Left Pill + Right Circular Disc)
              Positioned(
                left: 12,
                right: 12,
                bottom: bottomInset + 14,
                child: Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 520),
                    child: Row(
                      children: [
                        // Left floating `.nav_pill`
                        Expanded(
                          child: Container(
                            key: const ValueKey<String>('agile_nav_pill'),
                            height: 58,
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
                                  active: _activeTrackPage == _pageQueue,
                                  onTap: () {
                                    WindChimeHaptics.tap();
                                    _switchTrackPage(_pageQueue);
                                  },
                                ),
                                const SizedBox(width: 4),
                                _AgilePillTab(
                                  label: l10n.libraryHeaderTitle,
                                  active: _activeTrackPage == _pageLibrary,
                                  onTap: () {
                                    WindChimeHaptics.tap();
                                    _switchTrackPage(_pageLibrary);
                                  },
                                ),
                                const SizedBox(width: 4),
                                _AgilePillTab(
                                  label: l10n.settingsTitle,
                                  active: _activeTrackPage == _pageSettings,
                                  onTap: () {
                                    WindChimeHaptics.tap();
                                    _switchTrackPage(_pageSettings);
                                  },
                                ),
                              ],
                            ),
                          ),
                        ),
                        const SizedBox(width: 12),
                        // Right floating circular `.mini_disc`
                        _AgileMiniDiscButton(
                          key: _miniDiscKey,
                          onTap: _openPlayer,
                        ),
                      ],
                    ),
                  ),
                ),
              ),

              // Layer 4: Fullscreen Player Overlay blooming directly out of `.mini_disc`
              if (_playerMounted)
                Positioned.fill(
                  child: IgnorePointer(
                    ignoring: !_playerOpen,
                    child: AgilePlayerOverlay(
                      animation: _playerOverlayCtrl,
                      originCenter: _discOriginCenter,
                      onClose: _closePlayer,
                      onOpenQueue: () {
                        _closePlayer();
                        _switchTrackPage(_pageQueue);
                      },
                      onOpenSettings: () {
                        _closePlayer();
                        _switchTrackPage(_pageSettings);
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
    required this.active,
    required this.onTap,
  });

  final String label;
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
          padding: const EdgeInsets.symmetric(horizontal: 6),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(999),
            color: active ? AgileUiColors.surfaceActive : Colors.transparent,
          ),
          alignment: Alignment.center,
          child: Text(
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

/// Circular `58×58` `.mini_disc` with isolated 5Hz conic progress ring, darkened cover art,
/// centered Play/Pause glyph, and subtle accent glow while playing.
class _AgileMiniDiscButton extends ConsumerStatefulWidget {
  const _AgileMiniDiscButton({super.key, required this.onTap});

  final VoidCallback onTap;

  @override
  ConsumerState<_AgileMiniDiscButton> createState() =>
      _AgileMiniDiscButtonState();
}

class _AgileMiniDiscButtonState extends ConsumerState<_AgileMiniDiscButton> {
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    final isPlaying = ref.watch(playbackProvider.select((s) => s.isPlaying));
    final thumbPath = ref.watch(
      playbackProvider.select((s) => s.activeThumbCoverPath),
    );
    final accent = Theme.of(context).colorScheme.primary;

    return GestureDetector(
      key: const ValueKey<String>('agile_mini_disc'),
      behavior: HitTestBehavior.opaque,
      onTapDown: (_) => setState(() => _pressed = true),
      onTapUp: (_) => setState(() => _pressed = false),
      onTapCancel: () => setState(() => _pressed = false),
      onTap: widget.onTap,
      child: AnimatedScale(
        scale: _pressed ? 0.94 : 1.0,
        duration: const Duration(milliseconds: 150),
        curve: Curves.easeOut,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 220),
          width: 58,
          height: 58,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: AgileUiColors.dockBg,
            border: Border.all(color: AgileUiColors.line, width: 1.0),
            boxShadow: [
              const BoxShadow(
                color: Color.fromRGBO(0, 0, 0, 0.60),
                offset: Offset(0, 10),
                blurRadius: 30,
              ),
              if (isPlaying)
                BoxShadow(
                  color: accent.withValues(alpha: 0.28),
                  blurRadius: 16,
                  spreadRadius: 0,
                ),
            ],
          ),
          child: Stack(
            fit: StackFit.expand,
            children: [
              // Isolated 5Hz circular progress ring (`.disc_ring`)
              _AgileMiniDiscRing(accentColor: accent),
              // Inner darkened cover photo (`inset: 6px`)
              Padding(
                padding: const EdgeInsets.all(6),
                child: AgileCoverBox(
                  coverPath: thumbPath,
                  size: 46,
                  borderRadius: 23,
                  cacheWidth: 96,
                  placeholderIconSize: 18,
                  darkenOverlay: 0.32,
                ),
              ),
              // Centered crisp white Play/Pause icon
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
      ),
    );
  }
}

class _AgileMiniDiscRing extends ConsumerWidget {
  const _AgileMiniDiscRing({required this.accentColor});

  final Color accentColor;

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
        ),
      ),
    );
  }
}

class _DiscProgressRingPainter extends CustomPainter {
  const _DiscProgressRingPainter({
    required this.progress,
    required this.accentColor,
  });

  final double progress;
  final Color accentColor;

  @override
  void paint(Canvas canvas, Size size) {
    const strokeWidth = 3.2;
    final center = Offset(size.width * 0.5, size.height * 0.5);
    final radius = (size.shortestSide - strokeWidth) * 0.5;
    final rect = Rect.fromCircle(center: center, radius: radius);

    final trackPaint = Paint()
      ..color = Colors.white.withValues(alpha: 0.20)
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
        oldDelegate.accentColor != accentColor;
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
