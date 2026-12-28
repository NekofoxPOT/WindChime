import 'package:material_ui/material_ui.dart';
import 'package:windchime/core/ui_host/windchime_ui_contract.dart';
import 'package:windchime/core/ui_host/windchime_ui_mode.dart';
import 'package:windchime/ui/native_ui/native_ui_shell.dart';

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
  Widget buildRoot(BuildContext context, {required bool autoStartEngine}) {
    return WindChimeNativeShellPage(autoStartEngine: autoStartEngine);
  }
}
