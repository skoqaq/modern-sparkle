import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:clashmodern/src/core/app_state.dart';
import 'package:clashmodern/src/views/general_view.dart';
import 'package:clashmodern/src/widgets/cm_widgets.dart';

import 'mocks.dart';

const _publicKey = 'age1pq1testpublickey000000000000000000000000000000000';
const _secretKey =
    'AGE-SECRET-KEY-PQ-1TESTPRIVATEKEY00000000000000000000000000';

Future<void> _openBackupDialog(WidgetTester tester, Harness h) async {
  if (find.byType(GeneralView).evaluate().isEmpty) {
    await h.app.selectPage(AppPage.proxies);
    await tester.pumpAndSettle();
    await h.app.selectPage(AppPage.general);
    await tester.pumpAndSettle();
  }
  await tester.scrollUntilVisible(
    find.text('Backup'),
    300,
    scrollable: find
        .descendant(
          of: find.byType(GeneralView),
          matching: find.byType(Scrollable),
        )
        .first,
  );
  await tester.pumpAndSettle();
  final create = find.widgetWithText(CmActionButton, 'Create');
  await tester.ensureVisible(create);
  await tester.pumpAndSettle();
  await tester.tap(create);
  await tester.pumpAndSettle();
  expect(find.text('Create Backup'), findsOneWidget);
}

void main() {
  testWidgets(
    'backup keygen fills recipient and clears secret on mode switch',
    (tester) async {
      final h = await Harness.boot(tester, size: const Size(1000, 800));
      await _openBackupDialog(tester, h);

      // Modern uses one Cancel action in the dialog footer.
      expect(find.text('Cancel'), findsOneWidget);

      await tester.tap(find.textContaining('Recipient (age1pq1'));
      await tester.pumpAndSettle();
      expect(find.text('Generate key pair'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('backup-private-key-panel')),
        findsNothing,
      );

      await tester.tap(find.byKey(const ValueKey('backup-generate-keypair')));
      await tester.pumpAndSettle();

      expect(h.core.calls, contains('backup-keygen'));
      final field = tester.widget<TextField>(
        find.byKey(const ValueKey('backup-recipient-field')),
      );
      expect(field.controller!.text, _publicKey);
      expect(
        find.byKey(const ValueKey('backup-private-key-panel')),
        findsOneWidget,
      );
      expect(find.textContaining(_secretKey), findsOneWidget);
      expect(
        find.textContaining('does not save this private key'),
        findsOneWidget,
      );
      expect(find.text('Copy private key'), findsOneWidget);
      expect(find.text('Save as .txt'), findsOneWidget);

      // Switching encryption mode drops the in-memory secret reference.
      await tester.tap(find.textContaining('Passphrase (age scrypt)'));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('backup-private-key-panel')),
        findsNothing,
      );
      await tester.tap(find.textContaining('Recipient (age1pq1'));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('backup-private-key-panel')),
        findsNothing,
      );
      expect(find.textContaining(_secretKey), findsNothing);
    },
  );

  testWidgets('closing the backup dialog clears generated private key state', (
    tester,
  ) async {
    final h = await Harness.boot(tester, size: const Size(1000, 800));
    await _openBackupDialog(tester, h);

    await tester.tap(find.textContaining('Recipient (age1pq1'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('backup-generate-keypair')));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('backup-private-key-panel')),
      findsOneWidget,
    );

    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(find.text('Create Backup'), findsNothing);
    expect(find.textContaining(_secretKey), findsNothing);

    // Reopening starts from a clean state: no secret and an empty recipient.
    await _openBackupDialog(tester, h);
    await tester.tap(find.textContaining('Recipient (age1pq1'));
    await tester.pumpAndSettle();
    final field = tester.widget<TextField>(
      find.byKey(const ValueKey('backup-recipient-field')),
    );
    expect(field.controller!.text, isEmpty);
    expect(
      find.byKey(const ValueKey('backup-private-key-panel')),
      findsNothing,
    );
    expect(find.textContaining(_secretKey), findsNothing);
  });

  testWidgets('backup export dialog renders without overflow at 320dp', (
    tester,
  ) async {
    final h = await Harness.boot(
      tester,
      size: const Size(320, 640),
      android: true,
    );
    await _openBackupDialog(tester, h);
    await tester.tap(find.textContaining('Recipient (age1pq1'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('backup-generate-keypair')));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(
      find.byKey(const ValueKey('backup-private-key-panel')),
      findsOneWidget,
    );
  });
}
