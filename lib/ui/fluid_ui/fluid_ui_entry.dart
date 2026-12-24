import 'package:material_ui/material_ui.dart';
import 'package:windchime/core/ui_host/windchime_ui_contract.dart';
import 'package:windchime/core/ui_host/windchime_ui_mode.dart';
import 'package:windchime/ui/fluid_ui/shell/main_shell_page.dart';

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
  Widget buildRoot(BuildContext context, {required bool autoStartEngine}) {
    return WindChimeMainShellPage(autoStartEngine: autoStartEngine);
  }
}
