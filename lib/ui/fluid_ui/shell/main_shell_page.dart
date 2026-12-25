import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:windchime/core/platform/platform_bridge.dart';
import 'package:windchime/ui/fluid_ui/shell/confirm_dialog_modal.dart';
import 'package:windchime/ui/fluid_ui/shell/floating_taskbar.dart';
import 'package:windchime/core/state/navigation_state.dart';
import 'package:windchime/core/state/windchime_state.dart';
import 'package:windchime/ui/fluid_ui/theme/windchime_glass_theme.dart';
import 'package:windchime/ui/fluid_ui/theme/windchime_motion.dart';
import 'package:windchime/ui/fluid_ui/widgets/ambient_cover_backdrop.dart';
import 'package:windchime/ui/fluid_ui/widgets/frosted_backdrop_host.dart';
import 'package:windchime/ui/fluid_ui/widgets/windchime_toast.dart';
import 'package:windchime/ui/fluid_ui/features/library/library_page.dart';
import 'package:windchime/ui/fluid_ui/features/onboarding/onboarding_overlay.dart';
import 'package:windchime/ui/fluid_ui/features/player/audio_pipeline_overlay.dart';
import 'package:windchime/ui/fluid_ui/features/player/player_page.dart';
import 'package:windchime/ui/fluid_ui/features/player/sleep_timer_modal.dart';
import 'package:windchime/ui/fluid_ui/features/queue/queue_page.dart';
import 'package:windchime/ui/fluid_ui/features/settings/avatar_crop_modal.dart';
import 'package:windchime/ui/fluid_ui/features/settings/hsv_color_picker_modal.dart';
import 'package:windchime/ui/fluid_ui/features/settings/settings_page.dart';

/// Root 4-Screen Liquid Glass Horizontal Shell (doc/03 & AGENTS.md Red Line #6):
///
/// - Page 0: Queue | Page 1: Player (default landing) | Page 2: Library | Page 3: Settings.
/// - STRICTLY uses `NeverScrollableScrollPhysics(parent: BouncingScrollPhysics())` on the
///   content `PageView`: user touch swipes in content area are 100% blocked, while
///   programmatic Taskbar tab switches glide with exact `300ms` jelly elastic overshoot!
/// - Hosts smooth entry+exit modal transitions and the 12-state hierarchical `PopScope`.
class WindChimeMainShellPage extends ConsumerStatefulWidget {
  const WindChimeMainShellPage({super.key, this.autoStartEngine = true});

  final bool autoStartEngine;

  @override
  ConsumerState<WindChimeMainShellPage> createState() =>
      _WindChimeMainShellPageState();
}

class _WindChimeMainShellPageState
    extends ConsumerState<WindChimeMainShellPage> {
  final GlobalKey _backdropStackKey = GlobalKey();
  late final PageController _pageController;
  int _lastAnimatedPage = ShellPageIndex.player;

  @override
  void initState() {
    super.initState();
    final initial = ref.read(shellNavigationProvider).activePage;
    _lastAnimatedPage = initial;
    _pageController = PageController(initialPage: initial);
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
    super.dispose();
  }

  void _animateToPage(int page) {
    if (_lastAnimatedPage == page) return;
    _lastAnimatedPage = page;
    if (_pageController.hasClients) {
      // Exact CSS `page.css:16`: `transition: transform 0.3s cubic-bezier(0.175, 0.885, 0.32, 1.275)`
      unawaited(
        _pageController.animateToPage(
          page,
          duration: WindChimeMotion.standard,
          curve: WindChimeMotion.jelly,
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    // Strictly select only discrete non-5Hz slices so 200ms progress ticks NEVER rebuild shell!
    final isLightCover = WindChimeGlassTheme.of(context).isLightCover;

    // Secondary anti-flash gate: if launched with deferred `autoStartEngine: true` (e.g. without
    // pre-bootstrapping in `main()`), hold a clean pearl canvas until SQLite settings & onboarding
    // status have hydrated so the main Player UI NEVER flashes ahead of Welcome Onboarding.
    if (widget.autoStartEngine) {
      final readyOrErrored = ref.watch(
        engineBootstrapProvider.select((s) => s.ready || s.error != null),
      );
      if (!readyOrErrored) {
        return const Scaffold(
          backgroundColor: Color(0xFFF6F4F7),
          body: SizedBox.expand(),
        );
      }
    }

    // Sync PageController reactively whenever activePage changes
    ref.listen<int>(
      shellNavigationProvider.select((s) => s.activePage),
      (_, nextPage) => _animateToPage(nextPage),
    );

    // Dynamic status bar icon brightness matching cover luminance (`L > 128` -> dark icons)
    final overlayStyle = isLightCover
        ? SystemUiOverlayStyle.dark.copyWith(
            statusBarColor: Colors.transparent,
            systemNavigationBarColor: Colors.transparent,
          )
        : SystemUiOverlayStyle.light.copyWith(
            statusBarColor: Colors.transparent,
            systemNavigationBarColor: Colors.transparent,
          );

    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: overlayStyle,
      child: PopScope(
        canPop: false,
        onPopInvokedWithResult: (didPop, _) {
          if (didPop) return;
          final consumed = ref
              .read(shellNavigationProvider.notifier)
              .consumeBack();
          if (!consumed) {
            // State 12: Page 1 Player root — move app to background keeping playback alive!
            unawaited(WindChimePlatformBridge.instance.moveToBackground());
          }
        },
        child: Scaffold(
          backgroundColor: const Color(0xFFEAEAEA),
          resizeToAvoidBottomInset: false,
          body: _ShellFrostedBackdropWrapper(
            backdropKey: _backdropStackKey,
            pageController: _pageController,
            child: Stack(
              key: _backdropStackKey,
              fit: StackFit.expand,
              children: [
                // Layer 1: Isolated Fullscreen Ambient Blurred Album Cover Canvas
                const _ShellAmbientBackdropLayer(),

                // Layer 2: 4-Screen Horizontal Space (blocks user swipe, allows jelly overshoot!)
                // Each screen is strictly clipped (`page.css:24` `.page > * { overflow: hidden }`)
                // so off-edge animations NEVER bleed into neighboring pages during transitions.
                PageView(
                  controller: _pageController,
                  physics: const NeverScrollableScrollPhysics(
                    parent: BouncingScrollPhysics(),
                  ),
                  children: const [
                    ClipRect(child: WindChimeQueuePage()),
                    ClipRect(child: WindChimePlayerPage()),
                    ClipRect(child: WindChimeLibraryPage()),
                    ClipRect(child: WindChimeSettingsPage()),
                  ],
                ),

                // Layer 3: 3-State Floating Liquid Glass Taskbar + Mini Bar + Fullscreen Scrub
                WindChimeFloatingTaskbar(
                  onSelectPage: (index) => ref
                      .read(shellNavigationProvider.notifier)
                      .setPage(index),
                ),

                // Layer 4: Isolated Smooth Entry + Exit Animated Modal Host
                const _ShellModalHostLayer(),

                // Layer 5: Isolated Cat-Fox Floating Liquid Glass Toast Overlay
                const _ShellToastLayer(),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _ShellFrostedBackdropWrapper extends ConsumerWidget {
  const _ShellFrostedBackdropWrapper({
    required this.backdropKey,
    required this.pageController,
    required this.child,
  });

  final GlobalKey backdropKey;
  final PageController pageController;
  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final coverPath = ref.watch(
      playbackProvider.select((s) => s.activeMediumCoverPath),
    );
    final blurIntensity = ref.watch(
      uiPrefsProvider.select((s) => s.blurIntensity),
    );
    return WindChimeFrostedBackdropHost(
      coverPath: coverPath,
      blurIntensity: blurIntensity,
      backdropKey: backdropKey,
      extraRepaintListenable: pageController,
      child: child,
    );
  }
}

class _ShellAmbientBackdropLayer extends ConsumerWidget {
  const _ShellAmbientBackdropLayer();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final coverPath = ref.watch(
      playbackProvider.select((s) => s.activeMediumCoverPath),
    );
    final blurIntensity = ref.watch(
      uiPrefsProvider.select((s) => s.blurIntensity),
    );
    final accentColor = ref.watch(uiPrefsProvider.select((s) => s.accentColor));
    final glass = WindChimeGlassTheme.of(context);
    return WindChimeAmbientBackdrop(
      coverPath: coverPath,
      blurIntensity: blurIntensity,
      accentColor: accentColor,
      isHighContrastCover: glass.isHighContrastCover,
      isLightCover: glass.isLightCover,
    );
  }
}

class _ShellModalHostLayer extends ConsumerWidget {
  const _ShellModalHostLayer();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final nav = ref.watch(shellNavigationProvider);
    return _AnimatedModalHost(nav: nav);
  }
}

class _ShellToastLayer extends ConsumerWidget {
  const _ShellToastLayer();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final toast = ref.watch(toastProvider);
    return WindChimeToastOverlay(
      message: toast.message,
      visible: toast.visible,
    );
  }
}

/// Retains the outgoing modal widget during its 240ms fade/scale-down exit animation so
/// closing Sleep Timer, Color Picker, Track Detail, Tab Editor, or Confirm Dialog never
/// flashes or snaps out abruptly.
class _AnimatedModalHost extends ConsumerStatefulWidget {
  const _AnimatedModalHost({required this.nav});

  final ShellNavigationState nav;

  @override
  ConsumerState<_AnimatedModalHost> createState() => _AnimatedModalHostState();
}

class _AnimatedModalHostState extends ConsumerState<_AnimatedModalHost>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  ActiveModalKind _renderedModal = ActiveModalKind.none;
  ConfirmDialogPayload? _cachedConfirmPayload;
  AvatarSourceImage? _cachedAvatarCropSource;
  Rect? _cachedModalOriginRect;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 420),
      reverseDuration: const Duration(milliseconds: 380),
    )..addStatusListener(_onAnimStatus);
    _syncFromNav(widget.nav, animate: false);
  }

  @override
  void didUpdateWidget(covariant _AnimatedModalHost oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.nav.activeModal != widget.nav.activeModal ||
        oldWidget.nav.detailTrackId != widget.nav.detailTrackId ||
        oldWidget.nav.confirmDialog != widget.nav.confirmDialog ||
        oldWidget.nav.avatarCropSource != widget.nav.avatarCropSource) {
      _syncFromNav(widget.nav, animate: true);
    }
  }

  bool _isRootModal(ActiveModalKind kind) {
    return kind == ActiveModalKind.sleepTimer ||
        kind == ActiveModalKind.audioPipeline ||
        kind == ActiveModalKind.colorPicker ||
        kind == ActiveModalKind.confirmDialog ||
        kind == ActiveModalKind.avatarCrop ||
        kind == ActiveModalKind.onboarding;
  }

  void _syncFromNav(ShellNavigationState nav, {required bool animate}) {
    if (_isRootModal(nav.activeModal)) {
      _renderedModal = nav.activeModal;
      _cachedConfirmPayload = nav.confirmDialog;
      _cachedAvatarCropSource = nav.avatarCropSource;
      _cachedModalOriginRect = nav.modalOriginRect;
      if (animate) {
        _controller.forward();
      } else {
        _controller.value = 1.0;
      }
    } else if (_renderedModal != ActiveModalKind.none) {
      if (animate) {
        _controller.reverse();
      } else {
        _controller.value = 0.0;
        _renderedModal = ActiveModalKind.none;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) {
            ref
                .read(shellNavigationProvider.notifier)
                .setRenderedModal(ActiveModalKind.none);
          }
        });
      }
    }
  }

  void _onAnimStatus(AnimationStatus status) {
    if (status == AnimationStatus.dismissed &&
        !_isRootModal(widget.nav.activeModal) &&
        mounted) {
      setState(() => _renderedModal = ActiveModalKind.none);
      ref
          .read(shellNavigationProvider.notifier)
          .setRenderedModal(ActiveModalKind.none);
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_renderedModal == ActiveModalKind.none) {
      return const SizedBox.shrink();
    }

    final Widget? modalChild = switch (_renderedModal) {
      ActiveModalKind.sleepTimer => WindChimeSleepTimerModal(
        animation: _controller,
        originRect: _cachedModalOriginRect,
      ),
      ActiveModalKind.audioPipeline => WindChimeAudioPipelineModal(
        animation: _controller,
        originRect: _cachedModalOriginRect,
      ),
      ActiveModalKind.colorPicker => const WindChimeColorPickerModal(),
      ActiveModalKind.confirmDialog when _cachedConfirmPayload != null =>
        WindChimeConfirmDialogModal(payload: _cachedConfirmPayload!),
      ActiveModalKind.avatarCrop when _cachedAvatarCropSource != null =>
        WindChimeAvatarCropModal(source: _cachedAvatarCropSource!),
      ActiveModalKind.onboarding => Consumer(
        builder: (context, ref, _) => WindChimeOnboardingOverlay(
          onFinished: () =>
              ref.read(shellNavigationProvider.notifier).closeModal(),
        ),
      ),
      _ => null,
    };

    if (modalChild == null) return const SizedBox.shrink();

    final isInteractive = _isRootModal(widget.nav.activeModal);
    final bool usesOneShotMorph =
        _renderedModal == ActiveModalKind.sleepTimer ||
        _renderedModal == ActiveModalKind.audioPipeline;

    return Positioned.fill(
      child: IgnorePointer(
        ignoring: !isInteractive,
        child: usesOneShotMorph
            ? Stack(fit: StackFit.expand, children: [modalChild])
            : AnimatedBuilder(
                animation: _controller,
                builder: (context, child) {
                  final t = Curves.ease.transform(_controller.value);
                  return Opacity(opacity: t.clamp(0.0, 1.0), child: child);
                },
                child: Stack(fit: StackFit.expand, children: [modalChild]),
              ),
      ),
    );
  }
}
