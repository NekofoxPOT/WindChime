import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:windchime/core/state/navigation_state.dart';
import 'package:windchime/core/state/windchime_state.dart';
import 'package:windchime/core/theme/windchime_brand_colors.dart';
import 'package:windchime/core/ui_host/windchime_ui_contract.dart';
import 'package:windchime/core/ui_host/windchime_ui_mode.dart';
import 'package:windchime/ui/native_ui/native_ui_shell.dart';
import 'package:windchime/ui/native_ui/native_ui_theme.dart';

/// Lightweight pure-black official Android Material 3 UI (`native_ui` / 简约, D14)
/// engineered for low-end & legacy Android devices (zero BackdropFilter, zero blur).
class NativeUiEntry implements WindChimeThemeEntry {
  const NativeUiEntry();

  @override
  WindChimeUiMode get mode => WindChimeUiMode.native;

  @override
  bool get isImplemented => true;

  @override
  bool get supportsGlassBlur => false;

  @override
  bool get supportsAccentCustomization => true;

  @override
  bool get supportsAvatar => false;

  @override
  int get defaultHomePage => ShellPageIndex.player;

  @override
  WindChimeResolvedTheme buildTheme(
    WidgetRef ref, {
    required String? systemFontFamily,
  }) {
    final prefs = ref.watch(
      uiPrefsProvider.select((s) {
        final nativePrefs = s.prefsFor(WindChimeUiMode.native);
        return (
          accentColor: nativePrefs.accentColor,
          accentFromCover: nativePrefs.accentFromCover,
        );
      }),
    );
    Color effectiveAccent = prefs.accentColor;
    if (prefs.accentFromCover) {
      final palette = ref.watch(playbackProvider.select((s) => s.coverPalette));
      final mediumCover = ref.watch(
        playbackProvider.select((s) => s.activeMediumCoverPath),
      );
      effectiveAccent = resolveCoverAutoAccentColor(
        userAccent: prefs.accentColor,
        accentFromCover: true,
        hasCustomCover: mediumCover != null && mediumCover.isNotEmpty,
        palette: palette,
        isLightCover: false,
      );
    }
    return WindChimeResolvedTheme(
      themeData: buildNativeUiThemeData(
        accentColor: effectiveAccent,
        systemFontFamily: systemFontFamily,
      ),
      animationDuration: const Duration(milliseconds: 160),
    );
  }

  @override
  Widget buildRoot(BuildContext context, {required bool autoStartEngine}) {
    return WindChimeNativeShellPage(autoStartEngine: autoStartEngine);
  }
}
