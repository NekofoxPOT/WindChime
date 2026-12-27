import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:windchime/core/state/windchime_state.dart';
import 'package:windchime/core/l10n/windchime_l10n.dart';
import 'package:windchime/ui/fluid_ui/theme/windchime_glass_theme.dart';
import 'package:windchime/ui/fluid_ui/theme/windchime_motion.dart';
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
    final glassTheme = ref.watch(windChimeGlassThemeProvider);
    final systemFontFamily = ref.watch(
      systemFontProvider.select((s) => s.familyName),
    );
    final l10n = ref.watch(windChimeL10nProvider);
    final themeData = buildWindChimeThemeData(
      glassTheme,
      systemFontFamily: systemFontFamily,
    );

    return MaterialApp(
      title: l10n.appName,
      debugShowCheckedModeBanner: false,
      theme: themeData,
      themeAnimationDuration: WindChimeMotion.standard,
      themeAnimationCurve: Curves.ease,
      home: WindChimeUiHostRouter(autoStartEngine: autoStartEngine),
    );
  }
}
