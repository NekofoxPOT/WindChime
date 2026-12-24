import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:windchime/core/l10n/windchime_l10n.dart';
import 'package:windchime/core/state/windchime_state.dart';
import 'package:windchime/core/ui_host/windchime_ui_mode.dart';

/// Safe native fallback screen rendered when an unimplemented theme slot
/// (`simple_ui`, `agile_ui`, or `web_ui`) is selected, ensuring users can always
/// return to `fluid_ui` in a single tap.
class WindChimeThemePlaceholderScaffold extends ConsumerWidget {
  const WindChimeThemePlaceholderScaffold({super.key, required this.mode});

  final WindChimeUiMode mode;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = ref.watch(windChimeL10nProvider);
    final accent = ref.watch(uiPrefsProvider.select((s) => s.accentColor));

    return Scaffold(
      backgroundColor: const Color(0xFFF6F4F7),
      body: SafeArea(
        child: Center(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 28),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  l10n.uiThemeModeLabel(mode),
                  style: const TextStyle(
                    fontSize: 22,
                    fontWeight: FontWeight.w700,
                    color: Color(0xFF222226),
                  ),
                ),
                const SizedBox(height: 10),
                Text(
                  mode.isWebThemeContainer
                      ? l10n.uiThemeWebComingSoonDesc
                      : l10n.uiThemeComingSoonDesc,
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    fontSize: 13.5,
                    height: 1.5,
                    color: Color(0xFF666670),
                  ),
                ),
                const SizedBox(height: 24),
                FilledButton(
                  style: FilledButton.styleFrom(
                    backgroundColor: accent,
                    foregroundColor: const Color(0xFF222226),
                    shape: const StadiumBorder(),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 24,
                      vertical: 12,
                    ),
                  ),
                  onPressed: () => unawaited(
                    ref
                        .read(uiPrefsProvider.notifier)
                        .setUiMode(WindChimeUiMode.fluid),
                  ),
                  child: Text(l10n.uiThemeReturnFluidBtn),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
