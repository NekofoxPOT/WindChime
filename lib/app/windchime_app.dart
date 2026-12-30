import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:windchime/core/l10n/windchime_l10n.dart';
import 'package:windchime/core/state/windchime_state.dart';
import 'package:windchime/ui/ui_host_router.dart';
import 'package:windchime/ui/windchime_ui_registry.dart';

/// Root 100% Pure Native Flutter WindChime (铃音) Application.
///
/// Theme resolution is delegated 100% polymorphically to [WindChimeThemeEntry.buildTheme]
/// so adding a future UI theme requires zero modifications here (D21).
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

    final entry = WindChimeUiRegistry.entryFor(uiMode);
    final resolvedTheme = entry.buildTheme(
      ref,
      systemFontFamily: systemFontFamily,
    );

    return MaterialApp(
      title: l10n.appName,
      debugShowCheckedModeBanner: false,
      theme: resolvedTheme.themeData,
      themeAnimationDuration: resolvedTheme.animationDuration,
      themeAnimationCurve: Curves.ease,
      home: WindChimeUiHostRouter(autoStartEngine: autoStartEngine),
    );
  }
}
