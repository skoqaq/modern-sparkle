import 'package:flutter_test/flutter_test.dart';

import 'mocks.dart';

/// Core contract (PLAN §4.3): profile text edits (`edit`, `profile-model-save`,
/// `profile-add-rule`) persist files without re-applying runtime.yaml — the
/// running config reloads only on select/download/refresh. The UI compensates
/// by refreshing the ACTIVE profile automatically after a successful save,
/// and never touches the running config for edits to inactive profiles.
void main() {
  testWidgets('saving the active profile editor refreshes the running config', (
    tester,
  ) async {
    final h = await Harness.boot(tester);
    // 'p1' is the active profile in the catalog fixture.
    await h.app.openProfileSectionsEditor('p1', rulesView: false);
    await tester.pumpAndSettle();

    h.core.calls.clear();
    await h.app.saveProfileEditor(<String, dynamic>{
      'proxies': <dynamic>[],
      'proxy-groups': <dynamic>[],
      'rules': <dynamic>[],
    });
    await tester.pumpAndSettle();

    expect(h.core.calls, contains('profile-model-save'));
    expect(h.core.calls, contains('select'));
    expect(h.core.calls.where((m) => m == 'refresh'), isEmpty);
    // profile-times is refreshed alongside so the age labels stay correct.
    expect(h.core.calls, contains('profile-times'));
    expect(h.app.editorModel, isNull);
    expect(tester.takeException(), isNull);
  });

  testWidgets('saving an inactive profile never touches the running config', (
    tester,
  ) async {
    final h = await Harness.boot(tester);
    // 'p2' is in the catalog but not selected.
    await h.app.openProfileSectionsEditor('p2', rulesView: false);
    await tester.pumpAndSettle();

    h.core.calls.clear();
    await h.app.saveProfileEditor(<String, dynamic>{
      'proxies': <dynamic>[],
      'proxy-groups': <dynamic>[],
      'rules': <dynamic>[],
    });
    await tester.pumpAndSettle();

    expect(h.core.calls, contains('profile-model-save'));
    expect(h.core.calls.where((m) => m == 'select'), isEmpty);
    expect(h.core.calls.where((m) => m == 'refresh'), isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('quick-add rule on the active profile refreshes once', (
    tester,
  ) async {
    final h = await Harness.boot(tester);
    expect(h.app.activeProfileId, 'p1');

    h.core.calls.clear();
    await h.app.addQuickRule('DOMAIN-SUFFIX,example.org,DIRECT');
    await tester.pumpAndSettle();

    expect(h.core.calls, contains('profile-add-rule'));
    expect(h.core.calls.where((m) => m == 'select'), hasLength(1));
    expect(h.core.calls.where((m) => m == 'refresh'), isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('duplicate quick-add rule does not refresh', (tester) async {
    final h = await Harness.boot(tester);
    const rule = 'DOMAIN-SUFFIX,example.org,DIRECT';

    await h.app.addQuickRule(rule);
    await tester.pumpAndSettle();
    // The mock reports added=true for the first occurrence.
    expect(h.core.calls.where((m) => m == 'select'), hasLength(1));

    await h.app.addQuickRule(rule);
    await tester.pumpAndSettle();
    // A duplicate only reports "already exists" and must not reload the
    // running config.
    expect(h.core.calls.where((m) => m == 'select'), hasLength(1));
    expect(tester.takeException(), isNull);
  });
}
