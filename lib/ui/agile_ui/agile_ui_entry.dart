import 'package:material_ui/material_ui.dart';
import 'package:windchime/core/ui_host/windchime_ui_contract.dart';
import 'package:windchime/core/ui_host/windchime_ui_mode.dart';
import 'package:windchime/ui/shared/theme_placeholder_scaffold.dart';

/// Reserved slot for the future expressive motion pure-native theme (`agile_ui`, D14).
class AgileUiEntry implements WindChimeThemeEntry {
  const AgileUiEntry();

  @override
  WindChimeUiMode get mode => WindChimeUiMode.agile;

  @override
  bool get isImplemented => false;

  @override
  bool get supportsGlassBlur => true;

  @override
  bool get supportsAccentCustomization => true;

  @override
  Widget buildRoot(BuildContext context, {required bool autoStartEngine}) {
    return const WindChimeThemePlaceholderScaffold(mode: WindChimeUiMode.agile);
  }
}
