import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:windchime/app/shell/main_shell_page.dart';
import 'package:windchime/app/state/windchime_state.dart';
import 'package:windchime/app/theme/windchime_glass_theme.dart';
import 'package:windchime/app/theme/windchime_l10n.dart';
import 'package:windchime/app/theme/windchime_motion.dart';

/// Root 100% Pure Native Flutter WindChime (铃音) Application.
class WindChimeApp extends StatelessWidget {
  const WindChimeApp({super.key, this.autoStartEngine = true});

  final bool autoStartEngine;

  @override
  Widget build(BuildContext context) {
    return ProviderScope(
      child: _WindChimeThemedRoot(autoStartEngine: autoStartEngine),
    );
  }
}

class _WindChimeThemedRoot extends ConsumerWidget {
  const _WindChimeThemedRoot({required this.autoStartEngine});

  final bool autoStartEngine;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final glassTheme = ref.watch(windChimeGlassThemeProvider);
    final l10n = ref.watch(windChimeL10nProvider);
    final themeData = buildWindChimeThemeData(glassTheme);

    return MaterialApp(
      title: l10n.appName,
      debugShowCheckedModeBanner: false,
      theme: themeData,
      themeAnimationDuration: WindChimeMotion.standard,
      themeAnimationCurve: Curves.ease,
      home: WindChimeMainShellPage(autoStartEngine: autoStartEngine),
    );
  }
}
