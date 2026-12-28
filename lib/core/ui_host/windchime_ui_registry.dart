import 'package:windchime/core/ui_host/windchime_ui_contract.dart';
import 'package:windchime/core/ui_host/windchime_ui_mode.dart';
import 'package:windchime/ui/agile_ui/agile_ui_entry.dart';
import 'package:windchime/ui/fluid_ui/fluid_ui_entry.dart';
import 'package:windchime/ui/native_ui/native_ui_entry.dart';
import 'package:windchime/ui/web_ui/web_ui_entry.dart';

/// Central registry of all 4 WindChime UI forms (D14).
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
