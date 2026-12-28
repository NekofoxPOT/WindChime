import 'package:material_ui/material_ui.dart';
import 'package:windchime/core/ui_host/windchime_ui_contract.dart';
import 'package:windchime/core/ui_host/windchime_ui_mode.dart';
import 'package:windchime/ui/agile_ui/agile_ui_shell.dart';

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
  Widget buildRoot(BuildContext context, {required bool autoStartEngine}) {
    return WindChimeAgileShellPage(autoStartEngine: autoStartEngine);
  }
}
