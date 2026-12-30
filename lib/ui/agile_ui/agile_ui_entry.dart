import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:windchime/core/state/navigation_state.dart';
import 'package:windchime/core/state/windchime_state.dart';
import 'package:windchime/core/theme/windchime_brand_colors.dart';
import 'package:windchime/core/ui_host/windchime_ui_contract.dart';
import 'package:windchime/core/ui_host/windchime_ui_mode.dart';
import 'package:windchime/ui/agile_ui/agile_ui_shell.dart';
import 'package:windchime/ui/agile_ui/agile_ui_theme.dart';

/// Pure-native expressive floating-pill & circular-disc UI (`agile_ui` / 灵动, D14),
/// adapted 1:1 from the user's `angle_ui` design blueprint with zero WebView.
class AgileUiEntry implements WindChimeThemeEntry {
  const AgileUiEntry();

  @override
  WindChimeUiMode get mode => WindChimeUiMode.agile;

  @override
  bool get isImplemented => true;

  @override
  bool get supportsGlassBlur => false;

  @override
  bool get supportsAccentCustomization => true;

  @override
  bool get supportsAvatar => false;

  @override
  int get defaultHomePage => ShellPageIndex.queue;

  @override
  WindChimeResolvedTheme buildTheme(
    WidgetRef ref, {
    required String? systemFontFamily,
  }) {
    final prefs = ref.watch(
      uiPrefsProvider.select((s) {
        final agilePrefs = s.prefsFor(WindChimeUiMode.agile);
        return (
          accentColor: agilePrefs.accentColor,
          accentFromCover: agilePrefs.accentFromCover,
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
      themeData: buildAgileUiThemeData(
        accentColor: effectiveAccent,
        systemFontFamily: systemFontFamily,
      ),
      animationDuration: const Duration(milliseconds: 180),
    );
  }

  @override
  Widget buildRoot(BuildContext context, {required bool autoStartEngine}) {
    return WindChimeAgileShellPage(autoStartEngine: autoStartEngine);
  }
}
