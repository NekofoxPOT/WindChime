import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:windchime/app/platform/ohos_path_provider.dart';
import 'package:windchime/app/state/windchime_state.dart';
import 'package:windchime/app/windchime_app.dart';
import 'package:windchime/src/rust/frb_generated.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  OhosPathProvider.registerIfNeeded();
  await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
  SystemChrome.setSystemUIOverlayStyle(
    const SystemUiOverlayStyle(
      statusBarColor: Colors.transparent,
      systemNavigationBarColor: Colors.transparent,
    ),
  );
  await RustLib.init();

  // Pre-bootstrap Rust engine, SQLite settings, device capabilities, and onboarding state
  // BEFORE painting Frame 1 so fresh installs land directly on Welcome Onboarding with
  // zero flash of the main Player UI, and returning launches apply hydrated theme instantly.
  final container = ProviderContainer();
  await container.read(engineControllerProvider).start();

  runApp(WindChimeApp(container: container, autoStartEngine: false));
}
