import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:clashmodern/main.dart' as app;

// Batch B skeleton: device/emulator cold launch without VPN L2.
// Uses default engine init; full control matrix requires --home injection via dart-define (TODO).
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('cold launch shows material app', (tester) async {
    app.main(const []);
    await tester.pumpAndSettle(const Duration(seconds: 15));
    expect(find.byType(MaterialApp), findsWidgets);
  });
}
