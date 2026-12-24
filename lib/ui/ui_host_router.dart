import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:windchime/core/state/windchime_state.dart';
import 'package:windchime/core/ui_host/windchime_ui_registry.dart';

/// Root UI theme dispatcher mirroring `[Archive] LinMusic/entry/src/main/ets/pages/ui/ui.ets`
/// (D14: `fluid_ui` / `simple_ui` / `agile_ui` / `web_ui`).
class WindChimeUiHostRouter extends ConsumerWidget {
  const WindChimeUiHostRouter({super.key, this.autoStartEngine = true});

  final bool autoStartEngine;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final mode = ref.watch(uiPrefsProvider.select((s) => s.uiMode));
    final entry = WindChimeUiRegistry.entryFor(mode);
    return entry.buildRoot(context, autoStartEngine: autoStartEngine);
  }
}
