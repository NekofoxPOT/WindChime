import 'package:material_ui/material_ui.dart';
import 'package:windchime/core/ui_host/windchime_ui_contract.dart';
import 'package:windchime/core/ui_host/windchime_ui_mode.dart';
import 'package:windchime/ui/shared/theme_placeholder_scaffold.dart';

/// Reserved container slot for future personalized HTML theme packs (`web_ui`, D14).
///
/// Expected future directory layout mirroring HarmonyOS `pages/ui/web_ui.ets`:
/// - `{appFiles}/ui/web/rom/`  (imported read-only theme package archives)
/// - `{appFiles}/ui/web/data/` (active theme workspace & theme-local preferences)
///
/// Bridge commands MUST flow through [WindChimeUiBridgeContract] instead of legacy
/// untyped JS string proxies. **Zero WebView dependencies are permitted in v0.8.x.**
class WebUiEntry implements WindChimeThemeEntry {
  const WebUiEntry();

  @override
  WindChimeUiMode get mode => WindChimeUiMode.web;

  @override
  bool get isImplemented => false;

  @override
  bool get supportsGlassBlur => false;

  @override
  bool get supportsAccentCustomization => false;

  @override
  Widget buildRoot(BuildContext context, {required bool autoStartEngine}) {
    return const WindChimeThemePlaceholderScaffold(mode: WindChimeUiMode.web);
  }
}
