import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:windchime/core/platform/platform_bridge.dart';
import 'package:windchime/core/state/navigation_state.dart';
import 'package:windchime/core/state/windchime_state.dart';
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
  bool get supportsAvatar => false;

  @override
  int get defaultHomePage => ShellPageIndex.player;

  @override
  WindChimeResolvedTheme buildTheme(
    WidgetRef ref, {
    required String? systemFontFamily,
  }) {
    final accent = ref.watch(
      uiPrefsProvider.select((s) => s.prefsFor(WindChimeUiMode.web).accentColor),
    );
    final bool hasCustomFamily =
        systemFontFamily != null && systemFontFamily.isNotEmpty;
    final String? resolvedFontFamily = hasCustomFamily
        ? systemFontFamily
        : (WindChimePlatformBridge.instance.isAndroidHost
            ? 'sans-serif'
            : null);
    return WindChimeResolvedTheme(
      themeData: ThemeData(
        useMaterial3: true,
        brightness: Brightness.dark,
        fontFamily: resolvedFontFamily,
        fontFamilyFallback: hasCustomFamily
            ? const <String>['sans-serif']
            : null,
        colorScheme: ColorScheme.fromSeed(
          seedColor: accent,
          brightness: Brightness.dark,
        ),
        scaffoldBackgroundColor: const Color(0xFF0E0E12),
      ),
      animationDuration: const Duration(milliseconds: 180),
    );
  }

  @override
  Widget buildRoot(BuildContext context, {required bool autoStartEngine}) {
    return const WindChimeThemePlaceholderScaffold(mode: WindChimeUiMode.web);
  }
}
