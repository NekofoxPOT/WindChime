import 'package:windchime/core/ui_host/windchime_ui_contract.dart';
import 'package:windchime/core/ui_host/windchime_ui_mode.dart';
import 'package:windchime/ui/agile_ui/agile_ui_entry.dart';
import 'package:windchime/ui/fluid_ui/fluid_ui_entry.dart';
import 'package:windchime/ui/native_ui/native_ui_entry.dart';
import 'package:windchime/ui/web_ui/web_ui_entry.dart';

/// Central UI composition root registering all WindChime UI themes (D14 / D21).
///
/// Lives under `lib/ui/` so `lib/core/` stays 100% theme-agnostic with zero
/// reverse imports into any concrete theme package. Adding a new theme only
/// requires implementing [WindChimeThemeEntry] and registering it here.
abstract final class WindChimeUiRegistry {
  static const List<WindChimeThemeEntry> entries = <WindChimeThemeEntry>[
    FluidUiEntry(),
    NativeUiEntry(),
    AgileUiEntry(),
    WebUiEntry(),
  ];

  static WindChimeThemeEntry entryFor(WindChimeUiMode mode) {
    for (final entry in entries) {
      if (entry.mode == mode) return entry;
    }
    return entries.first;
  }
}
