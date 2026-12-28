import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:windchime/core/state/windchime_state.dart';
import 'package:windchime/core/l10n/windchime_l10n.dart';
import 'package:windchime/core/ui_host/windchime_ui_mode.dart';
import 'package:windchime/ui/agile_ui/agile_ui_theme.dart';
import 'package:windchime/ui/fluid_ui/theme/windchime_glass_theme.dart';
import 'package:windchime/ui/fluid_ui/theme/windchime_motion.dart';
import 'package:windchime/ui/native_ui/native_ui_theme.dart';
import 'package:windchime/ui/ui_host_router.dart';

/// Root 100% Pure Native Flutter WindChime (铃音) Application.
class WindChimeApp extends StatelessWidget {
  const WindChimeApp({
    super.key,
    this.autoStartEngine = true,
    this.container,
  });

  final bool autoStartEngine;
  final ProviderContainer? container;

  @override
  Widget build(BuildContext context) {
    final root = _WindChimeThemedRoot(autoStartEngine: autoStartEngine);
    if (container != null) {
      return UncontrolledProviderScope(container: container!, child: root);
    }
    return ProviderScope(child: root);
  }
}

class _WindChimeThemedRoot extends ConsumerWidget {
  const _WindChimeThemedRoot({required this.autoStartEngine});

  final bool autoStartEngine;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final uiMode = ref.watch(uiPrefsProvider.select((s) => s.uiMode));
    final systemFontFamily = ref.watch(
      systemFontProvider.select((s) => s.familyName),
    );
    final l10n = ref.watch(windChimeL10nProvider);

    final ThemeData themeData;
    final Duration themeAnimDuration;
    if (uiMode == WindChimeUiMode.native) {
      // Low-overhead pure-black official Material 3 theme: never rebuilds on album cover luminance!
      final accent = ref.watch(uiPrefsProvider.select((s) => s.accentColor));
      themeData = buildNativeUiThemeData(
        accentColor: accent,
        systemFontFamily: systemFontFamily,
      );
      themeAnimDuration = const Duration(milliseconds: 160);
    } else if (uiMode == WindChimeUiMode.agile) {
      final accent = ref.watch(uiPrefsProvider.select((s) => s.accentColor));
      themeData = buildAgileUiThemeData(
        accentColor: accent,
        systemFontFamily: systemFontFamily,
      );
      themeAnimDuration = const Duration(milliseconds: 180);
    } else {
      final glassTheme = ref.watch(windChimeGlassThemeProvider);
      themeData = buildWindChimeThemeData(
        glassTheme,
        systemFontFamily: systemFontFamily,
      );
      themeAnimDuration = WindChimeMotion.standard;
    }

    return MaterialApp(
      title: l10n.appName,
      debugShowCheckedModeBanner: false,
      theme: themeData,
      themeAnimationDuration: themeAnimDuration,
      themeAnimationCurve: Curves.ease,
      home: WindChimeUiHostRouter(autoStartEngine: autoStartEngine),
    );
  }
}
