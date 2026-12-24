import 'package:material_ui/material_ui.dart';
import 'package:windchime/core/ui_host/windchime_ui_contract.dart';
import 'package:windchime/core/ui_host/windchime_ui_mode.dart';
import 'package:windchime/ui/shared/theme_placeholder_scaffold.dart';

/// Reserved slot for the future minimalist pure-native theme (`simple_ui`, D14).
class SimpleUiEntry implements WindChimeThemeEntry {
  const SimpleUiEntry();

  @override
  WindChimeUiMode get mode => WindChimeUiMode.simple;

  @override
  bool get isImplemented => false;

  @override
  bool get supportsGlassBlur => false;

  @override
  bool get supportsAccentCustomization => true;

  @override
  Widget buildRoot(BuildContext context, {required bool autoStartEngine}) {
    return const WindChimeThemePlaceholderScaffold(mode: WindChimeUiMode.simple);
  }
}
