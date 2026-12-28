import 'package:material_ui/material_ui.dart';
import 'package:windchime/core/ui_host/windchime_ui_contract.dart';
import 'package:windchime/core/ui_host/windchime_ui_mode.dart';
import 'package:windchime/ui/simple_ui/simple_ui_shell.dart';

/// Lightweight pure-black native Material 3 UI (`simple_ui`, D14) engineered for
/// low-end & legacy Android devices (zero BackdropFilter, zero blur, simple slide/fade).
class SimpleUiEntry implements WindChimeThemeEntry {
  const SimpleUiEntry();

  @override
  WindChimeUiMode get mode => WindChimeUiMode.simple;

  @override
  bool get isImplemented => true;

  @override
  bool get supportsGlassBlur => false;

  @override
  bool get supportsAccentCustomization => true;

  @override
  Widget buildRoot(BuildContext context, {required bool autoStartEngine}) {
    return WindChimeSimpleShellPage(autoStartEngine: autoStartEngine);
  }
}
