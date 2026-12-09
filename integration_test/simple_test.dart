import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:windchime/app/windchime_app.dart';
import 'package:windchime/src/rust/frb_generated.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async => await RustLib.init());

  testWidgets('WindChime boots pure native shell cleanly', (tester) async {
    await tester.pumpWidget(const WindChimeApp());
    await tester.pumpAndSettle();
    expect(find.text('铃音 WindChime'), findsOneWidget);
  });
}
