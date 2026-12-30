import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:windchime/core/state/navigation_state.dart';
import 'package:windchime/core/ui_host/windchime_ui_contract.dart';
import 'package:windchime/core/ui_host/windchime_ui_mode.dart';
import 'package:windchime/ui/fluid_ui/shell/main_shell_page.dart';
import 'package:windchime/ui/fluid_ui/theme/windchime_glass_theme.dart';
import 'package:windchime/ui/fluid_ui/theme/windchime_motion.dart';

/// Primary 100% pure-native Liquid Glass UI entry (`fluid_ui`).
class FluidUiEntry implements WindChimeThemeEntry {
  const FluidUiEntry();

  @override
  WindChimeUiMode get mode => WindChimeUiMode.fluid;

  @override
  bool get isImplemented => true;

  @override
  bool get supportsGlassBlur => true;

  @override
  bool get supportsAccentCustomization => true;

  @override
  bool get supportsAvatar => true;

  @override
  int get defaultHomePage => ShellPageIndex.player;

  @override
  WindChimeResolvedTheme buildTheme(
    WidgetRef ref, {
    required String? systemFontFamily,
  }) {
    final glassTheme = ref.watch(windChimeGlassThemeProvider);
    return WindChimeResolvedTheme(
      themeData: buildWindChimeThemeData(
        glassTheme,
        systemFontFamily: systemFontFamily,
      ),
      animationDuration: WindChimeMotion.standard,
    );
  }

  @override
  Widget buildRoot(BuildContext context, {required bool autoStartEngine}) {
    return WindChimeMainShellPage(autoStartEngine: autoStartEngine);
  }
}
