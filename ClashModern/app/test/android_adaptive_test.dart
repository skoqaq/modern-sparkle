import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:clashmodern/src/core/app_state.dart';
import 'package:clashmodern/src/views/proxies_view.dart';
import 'package:clashmodern/src/widgets/cm_widgets.dart';

import 'mocks.dart';

void main() {
  testWidgets('Android phone landscape never uses desktop window controls', (
    tester,
  ) async {
    await Harness.boot(tester, size: const Size(844, 390), android: true);

    expect(find.byKey(const ValueKey('titlebar-pin')), findsNothing);
    expect(find.byKey(const ValueKey('titlebar-max')), findsNothing);
    expect(find.byKey(const ValueKey('hub-status')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Android phone system Back returns from page to hub', (
    tester,
  ) async {
    await Harness.boot(tester, size: const Size(390, 844), android: true);
    await tester.tap(find.byKey(const ValueKey('hub-proxies')));
    await tester.pumpAndSettle();
    expect(find.byType(ProxiesView), findsOneWidget);

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('hub-status')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Android tablet uses touch rail and persistent proxy panes', (
    tester,
  ) async {
    final h = await Harness.boot(
      tester,
      size: const Size(1600, 1000),
      android: true,
    );

    expect(find.byKey(const ValueKey('titlebar-pin')), findsNothing);
    expect(find.byKey(const ValueKey('android-rail-proxies')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('android-rail-proxies')));
    await tester.pumpAndSettle();

    expect(find.byType(ProxiesView), findsOneWidget);
    expect(find.text('Auto (url-test)'), findsWidgets);
    expect(find.text('HK-Premium'), findsWidgets);
    expect(tester.takeException(), isNull);

    await h.app.setSetting('mode', 'global');
    await tester.pumpAndSettle();
    await tester.tap(find.text('HK-Premium').last);
    await tester.pumpAndSettle();
    expect(h.app.groups['GLOBAL']['now'], 'HK-Premium');
    expect(tester.takeException(), isNull);
  });

  testWidgets('Tablet portrait detail and group survive live rotation', (
    tester,
  ) async {
    final h = await Harness.boot(
      tester,
      size: const Size(1000, 1600),
      android: true,
    );
    await h.app.selectPage(AppPage.proxies);
    await tester.pumpAndSettle();

    expect(find.text('Search groups'), findsOneWidget);
    expect(find.text('Search nodes'), findsNothing);
    await tester.tap(find.text('Auto (url-test)'));
    await tester.pumpAndSettle();
    expect(find.text('Search nodes'), findsOneWidget);

    tester.view.physicalSize = const Size(1600, 1000);
    await tester.pumpAndSettle();
    expect(find.text('Search groups'), findsOneWidget);
    expect(find.text('Search nodes'), findsOneWidget);

    tester.view.physicalSize = const Size(1000, 1600);
    await tester.pumpAndSettle();
    expect(find.text('Search groups'), findsNothing);
    expect(find.text('Search nodes'), findsOneWidget);

    await tester.tap(find.byTooltip('Back'));
    await tester.pumpAndSettle();
    expect(find.text('Search groups'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Tablet system Back closes portrait detail first', (
    tester,
  ) async {
    final h = await Harness.boot(
      tester,
      size: const Size(1000, 1600),
      android: true,
    );
    await h.app.selectPage(AppPage.proxies);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Auto (url-test)'));
    await tester.pumpAndSettle();
    expect(find.text('Search nodes'), findsOneWidget);

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('Search groups'), findsOneWidget);
    expect(find.text('Search nodes'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Tablet profile selector applies the selected subscription', (
    tester,
  ) async {
    final h = await Harness.boot(
      tester,
      size: const Size(1600, 1000),
      android: true,
    );
    await h.app.selectPage(AppPage.proxies);
    await tester.pumpAndSettle();

    await tester.tap(find.text('Home.yaml'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Local node list').last);
    await tester.pumpAndSettle();

    expect(h.app.activeProfileId, 'p2');
    expect(h.core.calls, contains('select'));
    expect(tester.takeException(), isNull);
  });

  testWidgets('Android settings hide the desktop hover navigator', (
    tester,
  ) async {
    final h = await Harness.boot(
      tester,
      size: const Size(1000, 1600),
      android: true,
    );
    await h.app.selectPage(AppPage.settings);
    await tester.pumpAndSettle();

    expect(find.byType(CmSectionNavigator), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Disconnected Android startup does not poll traffic totals', (
    tester,
  ) async {
    final h = await Harness.boot(
      tester,
      size: const Size(1000, 1600),
      android: true,
      state: stateFixture()..['connected'] = false,
    );

    expect(h.app.connected, isFalse);
    expect(h.core.calls, isNot(contains('traffic-totals')));
    expect(h.core.calls, isNot(contains('connection-list')));
    expect(find.byKey(const ValueKey('error-banner')), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('320x568 hub keeps 48dp rows and does not overflow', (
    tester,
  ) async {
    await Harness.boot(tester, size: const Size(320, 568), android: true);
    const ids = [
      'status',
      'proxies',
      'profiles',
      'connections',
      'rules',
      'logs',
      'general',
      'settings',
      'core',
    ];
    for (final id in ids) {
      final size = tester.getSize(find.byKey(ValueKey('hub-$id')));
      expect(size.height, greaterThanOrEqualTo(48), reason: 'hub-$id');
    }
    expect(find.text('ModernSparkle'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('large-font Android hub and connections do not overflow', (
    tester,
  ) async {
    final h = await Harness.boot(
      tester,
      size: const Size(390, 844),
      android: true,
      textScale: 1.3,
    );
    final context = tester.element(find.byKey(const ValueKey('hub-status')));
    expect(MediaQuery.textScalerOf(context).scale(1.0), 1.3);
    expect(find.byKey(const ValueKey('hub-status')), findsOneWidget);
    expect(tester.takeException(), isNull);

    await h.app.selectPage(AppPage.connections);
    await tester.pumpAndSettle();
    expect(find.text('Close All'), findsOneWidget);
    expect(find.text('Upload Speed'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('RTL Android hub mirrors brand and chevron order', (
    tester,
  ) async {
    await Harness.boot(
      tester,
      size: const Size(390, 844),
      android: true,
      rtl: true,
    );
    expect(
      Directionality.of(
        tester.element(find.byKey(const ValueKey('hub-status'))),
      ),
      TextDirection.rtl,
    );
    final mark = tester.getCenter(find.byType(CmBrandMark));
    final title = tester.getCenter(find.text('ModernSparkle'));
    expect(mark.dx, greaterThan(title.dx));
    final icon = tester.getCenter(
      find.descendant(
        of: find.byKey(const ValueKey('hub-proxies')),
        matching: find.byIcon(Icons.hub_outlined),
      ),
    );
    expect(
      icon.dx,
      greaterThan(tester.getCenter(find.byIcon(Icons.chevron_right).first).dx),
    );
    expect(tester.takeException(), isNull);
  });
}
