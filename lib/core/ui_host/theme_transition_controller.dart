import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:windchime/core/ui_host/windchime_ui_mode.dart';

/// State for the white-screen fade transition when switching UI themes.
class ThemeTransitionState {
  const ThemeTransitionState({
    this.isTransitioning = false,
    this.targetMode,
    this.sequence = 0,
  });

  final bool isTransitioning;
  final WindChimeUiMode? targetMode;
  final int sequence;

  ThemeTransitionState copyWith({
    bool? isTransitioning,
    WindChimeUiMode? targetMode,
    int? sequence,
  }) {
    return ThemeTransitionState(
      isTransitioning: isTransitioning ?? this.isTransitioning,
      targetMode: targetMode ?? this.targetMode,
      sequence: sequence ?? this.sequence,
    );
  }
}

/// Coordinates confirmed theme switches through the root white-screen fade veil.
class ThemeTransitionController extends Notifier<ThemeTransitionState> {
  @override
  ThemeTransitionState build() => const ThemeTransitionState();

  void requestSwitch(WindChimeUiMode mode) {
    if (state.isTransitioning) return;
    state = ThemeTransitionState(
      isTransitioning: true,
      targetMode: mode,
      sequence: state.sequence + 1,
    );
  }

  void completeSwitch() {
    if (!state.isTransitioning) return;
    state = ThemeTransitionState(
      isTransitioning: false,
      targetMode: null,
      sequence: state.sequence,
    );
  }
}

final themeTransitionProvider =
    NotifierProvider<ThemeTransitionController, ThemeTransitionState>(
      ThemeTransitionController.new,
    );
