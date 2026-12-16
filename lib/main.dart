import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:windchime/app/platform/ohos_path_provider.dart';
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
  runApp(const WindChimeApp());
}
