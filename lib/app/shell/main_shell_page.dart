import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:windchime/app/platform/platform_bridge.dart';
import 'package:windchime/app/shell/confirm_dialog_modal.dart';
import 'package:windchime/app/shell/floating_taskbar.dart';
import 'package:windchime/app/shell/navigation_state.dart';
import 'package:windchime/app/state/windchime_state.dart';
import 'package:windchime/app/theme/windchime_glass_theme.dart';
import 'package:windchime/app/theme/windchime_motion.dart';
import 'package:windchime/app/widgets/ambient_cover_backdrop.dart';
import 'package:windchime/app/widgets/windchime_toast.dart';
import 'package:windchime/features/library/library_page.dart';
import 'package:windchime/features/library/tab_editor_modal.dart';
import 'package:windchime/features/library/track_detail_modal.dart';
import 'package:windchime/features/onboarding/onboarding_overlay.dart';
import 'package:windchime/features/player/player_page.dart';
import 'package:windchime/features/player/sleep_timer_modal.dart';
import 'package:windchime/features/queue/queue_page.dart';
import 'package:windchime/features/settings/hsv_color_picker_modal.dart';
import 'package:windchime/features/settings/settings_page.dart';

/// Root 4-Screen Liquid Glass Horizontal Shell (doc/03 & AGENTS.md Red Line #6):
///
/// - Page 0: Queue | Page 1: Player (default landing) | Page 2: Library | Page 3: Settings.
/// - STRICTLY uses `NeverScrollableScrollPhysics` on the content `PageView` so horizontal
///   swipes in content area never conflict with queue swipe-to-delete or category tabs;
///   all page navigation happens via the bottom Taskbar touchstart absolute-snap strip!
/// - Hosts the 12-state hierarchical `PopScope` Back Gesture consumer (moving to background
///   at Page 1 root without killing background playback).
class WindChimeMainShellPage extends ConsumerStatefulWidget {
  const WindChimeMainShellPage({super.key, this.autoStartEngine = true});

  final bool autoStartEngine;

  @override
  ConsumerState<WindChimeMainShellPage> createState() =>
      _WindChimeMainShellPageState();
}

class _WindChimeMainShellPageState
    extends ConsumerState<WindChimeMainShellPage> {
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
      unawaited(
        _pageController.animateToPage(
          page,
          duration: WindChimeMotion.standard,
          curve: Curves.easeOutCubic,
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final nav = ref.watch(shellNavigationProvider);
    final pb = ref.watch(playbackProvider);
    final prefs = ref.watch(uiPrefsProvider);
    final toast = ref.watch(toastProvider);
    final glass = WindChimeGlassTheme.of(context);

    // Sync PageController reactively whenever activePage changes
    ref.listen<int>(
      shellNavigationProvider.select((s) => s.activePage),
      (_, nextPage) => _animateToPage(nextPage),
    );

    // Dynamic status bar icon brightness matching cover luminance (`L > 128` -> dark icons)
    final overlayStyle = glass.isLightCover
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
          backgroundColor: const Color(0xFF14131C),
          resizeToAvoidBottomInset: false,
          body: Stack(
            fit: StackFit.expand,
            children: [
              // Layer 1: Fullscreen Ambient Blurred Album Cover Canvas
              WindChimeAmbientBackdrop(
                coverPath: pb.activeMediumCoverPath,
                blurIntensity: prefs.blurIntensity,
                accentColor: prefs.accentColor,
              ),

              // Layer 2: 4-Screen Horizontal Space (NO content-area swipe per Red Line #6!)
              PageView(
                controller: _pageController,
                physics: const NeverScrollableScrollPhysics(),
                children: const [
                  WindChimeQueuePage(),
                  WindChimePlayerPage(),
                  WindChimeLibraryPage(),
                  WindChimeSettingsPage(),
                ],
              ),

              // Layer 3: 3-State Floating Liquid Glass Taskbar + Mini Bar + Fullscreen Scrub
              WindChimeFloatingTaskbar(
                onSelectPage: (index) => ref
                    .read(shellNavigationProvider.notifier)
                    .setPage(index),
              ),

              // Layer 4: Top-Most Modals (Sleep Timer / Color Picker / Track Detail / Tab Editor / Confirm)
              if (nav.activeModal == ActiveModalKind.sleepTimer)
                const WindChimeSleepTimerModal(),
              if (nav.activeModal == ActiveModalKind.colorPicker)
                const WindChimeColorPickerModal(),
              if (nav.activeModal == ActiveModalKind.trackDetail &&
                  nav.detailTrackId != null)
                WindChimeTrackDetailModal(trackId: nav.detailTrackId!),
              if (nav.activeModal == ActiveModalKind.tabEditor)
                const WindChimeTabEditorModal(),
              if (nav.activeModal == ActiveModalKind.confirmDialog &&
                  nav.confirmDialog != null)
                WindChimeConfirmDialogModal(payload: nav.confirmDialog!),
              if (nav.activeModal == ActiveModalKind.onboarding)
                WindChimeOnboardingOverlay(
                  onFinished: () =>
                      ref.read(shellNavigationProvider.notifier).closeModal(),
                ),

              // Layer 5: Cat-Fox Floating Liquid Glass Toast Overlay
              WindChimeToastOverlay(
                message: toast.message,
                visible: toast.visible,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
