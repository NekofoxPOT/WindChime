import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:windchime/core/state/navigation_state.dart';
import 'package:windchime/core/state/windchime_state.dart';
import 'package:windchime/core/ui_host/theme_transition_controller.dart';
import 'package:windchime/core/ui_host/windchime_ui_mode.dart';
import 'package:windchime/ui/windchime_ui_registry.dart';

/// Root UI theme dispatcher mirroring `[Archive] LinMusic/entry/src/main/ets/pages/ui/ui.ets`
/// (D14: `fluid_ui` / `native_ui` / `agile_ui` / `web_ui`), with a smooth pure-white
/// splash fade transition featuring the white-background WindChime emblem on confirmed
/// theme switches.
class WindChimeUiHostRouter extends ConsumerStatefulWidget {
  const WindChimeUiHostRouter({super.key, this.autoStartEngine = true});

  final bool autoStartEngine;

  @override
  ConsumerState<WindChimeUiHostRouter> createState() =>
      _WindChimeUiHostRouterState();
}

class _WindChimeUiHostRouterState extends ConsumerState<WindChimeUiHostRouter>
    with SingleTickerProviderStateMixin {
  late final AnimationController _veilController;
  int _lastHandledSeq = 0;
  bool _runningTransition = false;

  @override
  void initState() {
    super.initState();
    _veilController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 260),
      reverseDuration: const Duration(milliseconds: 300),
      value: 0.0,
    );
  }

  @override
  void dispose() {
    _veilController.dispose();
    super.dispose();
  }

  Future<void> _runWhiteFadeSwitch(WindChimeUiMode targetMode) async {
    if (_runningTransition) return;
    _runningTransition = true;
    try {
      // Phase 1: Smooth fade into pure white screen + white-bg WindChime icon.
      await _veilController.animateTo(
        1.0,
        duration: const Duration(milliseconds: 260),
        curve: Curves.easeOutCubic,
      );
      if (!mounted) return;

      // Phase 2: Commit theme switch behind the opaque white curtain so zero flash occurs,
      // clean transient modals/subpages, land on the target theme's self-declared home page,
      // sync its theme-scoped library tab selection, and keep active track lyrics in sync!
      final targetEntry = WindChimeUiRegistry.entryFor(targetMode);
      final navNotifier = ref.read(shellNavigationProvider.notifier);
      navNotifier.landOnThemeHome(targetEntry.defaultHomePage);
      await ref.read(uiPrefsProvider.notifier).setUiMode(targetMode);
      final targetVisibleTabs = ref.read(uiPrefsProvider).visibleTabs;
      if (targetVisibleTabs.isNotEmpty) {
        navNotifier.syncDefaultLibraryTab(targetVisibleTabs.first);
      }
      final activeTrackId = ref.read(playbackProvider).track?.id;
      if (activeTrackId != null) {
        unawaited(
          ref.read(trackLyricsProvider.notifier).loadForTrack(
                activeTrackId,
                ref.read(uiPrefsProvider).lyricsPriority,
              ),
        );
      }
      if (!mounted) return;

      // Brief hold so the new theme root completes first-frame layout cleanly.
      await Future<void>.delayed(const Duration(milliseconds: 180));
      if (!mounted) return;

      // Phase 3: Smooth fade out revealing the new theme.
      await _veilController.animateBack(
        0.0,
        duration: const Duration(milliseconds: 300),
        curve: Curves.easeInOutCubic,
      );
    } finally {
      _runningTransition = false;
      if (mounted) {
        ref.read(themeTransitionProvider.notifier).completeSwitch();
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final mode = ref.watch(uiPrefsProvider.select((s) => s.uiMode));

    ref.listen<ThemeTransitionState>(themeTransitionProvider, (prev, next) {
      if (next.isTransitioning &&
          next.targetMode != null &&
          next.sequence != _lastHandledSeq) {
        _lastHandledSeq = next.sequence;
        _runWhiteFadeSwitch(next.targetMode!);
      }
    });

    final entry = WindChimeUiRegistry.entryFor(mode);
    return Stack(
      fit: StackFit.expand,
      children: [
        KeyedSubtree(
          key: ValueKey<WindChimeUiMode>(mode),
          child: entry.buildRoot(
            context,
            autoStartEngine: widget.autoStartEngine,
          ),
        ),
        AnimatedBuilder(
          animation: _veilController,
          builder: (context, child) {
            final v = _veilController.value;
            if (v <= 0.001) return const SizedBox.shrink();
            final scale = 0.92 + 0.08 * Curves.easeOutCubic.transform(v);
            return AbsorbPointer(
              absorbing: true,
              child: Opacity(
                opacity: v.clamp(0.0, 1.0),
                child: ColoredBox(
                  color: Colors.white,
                  child: Center(
                    child: Transform.scale(
                      scale: scale,
                      child: child,
                    ),
                  ),
                ),
              ),
            );
          },
          child: Image.asset(
            'assets/images/icon_white_bg.png',
            width: 136,
            height: 136,
            filterQuality: FilterQuality.high,
          ),
        ),
      ],
    );
  }
}
