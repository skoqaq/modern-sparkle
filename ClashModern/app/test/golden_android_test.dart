@Tags(['golden'])
library;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:clashmodern/main.dart';
import 'package:clashmodern/src/core/app_state.dart';
import 'package:clashmodern/src/views/connections_view.dart';
import 'package:clashmodern/src/views/proxies_view.dart';
import 'package:clashmodern/src/widgets/cm_widgets.dart';

import 'mocks.dart';

// Legacy tablet goldens live next to this prefix (ClashModern/dist/screenshots/).
const _outPrefix = '../../dist/screenshots/android';
// New a11y goldens stay inside ClashModern/dist/screenshots/mobile/.
const _mobileDir = '../../dist/screenshots/mobile';

Future<void> _loadFonts() async {
  await (FontLoader(
    'MiSans',
  )..addFont(rootBundle.load('assets/MiSansVF.ttf'))).load();
  await (FontLoader(
    'MaterialIcons',
  )..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'))).load();
}

void main() {
  setUpAll(_loadFonts);

  for (final dark in [false, true]) {
    final theme = dark ? 'dark' : 'light';
    testWidgets('tablet landscape proxies $theme', (tester) async {
      final h = await Harness.boot(
        tester,
        size: const Size(1600, 1000),
        dark: dark,
        android: true,
      );
      await h.app.selectPage(AppPage.proxies);
      await tester.pumpAndSettle();
      await expectLater(
        find.byType(ClashModernApp),
        matchesGoldenFile('$_outPrefix-tablet-landscape-$theme.png'),
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('tablet portrait node detail $theme', (tester) async {
      final h = await Harness.boot(
        tester,
        size: const Size(1000, 1600),
        dark: dark,
        android: true,
      );
      await h.app.selectPage(AppPage.proxies);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Auto (url-test)'));
      await tester.pumpAndSettle();
      await expectLater(
        find.byType(ClashModernApp),
        matchesGoldenFile('$_outPrefix-tablet-portrait-$theme.png'),
      );
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('tablet landscape RTL proxies', (tester) async {
    final h = await Harness.boot(
      tester,
      size: const Size(1600, 1000),
      android: true,
      rtl: true,
    );
    await h.app.selectPage(AppPage.proxies);
    await tester.pumpAndSettle();
    expect(
      Directionality.of(tester.element(find.byType(AppShell))),
      TextDirection.rtl,
    );
    expect(find.byType(ProxiesView), findsOneWidget);
    await expectLater(
      h.goldenFinder,
      matchesGoldenFile('$_mobileDir/android-tablet-landscape-rtl-light.png'),
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('small-screen hub keeps 48dp targets without overflow', (
    tester,
  ) async {
    await Harness.boot(
      tester,
      size: const Size(320, 568),
      dpr: 2.0,
      android: true,
    );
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
      expect(size.width, greaterThanOrEqualTo(48), reason: 'hub-$id width');
      expect(size.height, greaterThanOrEqualTo(48), reason: 'hub-$id height');
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets('large-font connections fall back to the sort dropdown', (
    tester,
  ) async {
    final h = await Harness.boot(
      tester,
      size: const Size(390, 844),
      dpr: 2.0,
      android: true,
      textScale: 1.3,
    );
    await h.app.selectPage(AppPage.connections);
    await tester.pumpAndSettle();
    expect(find.byType(ConnectionsView), findsOneWidget);
    expect(find.text('Close All'), findsOneWidget);
    expect(find.text('Upload Speed'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('RTL hub places the brand mark after the title', (tester) async {
    await Harness.boot(
      tester,
      size: const Size(390, 844),
      dpr: 2.0,
      android: true,
      rtl: true,
    );
    expect(
      Directionality.of(tester.element(find.byType(AppShell))),
      TextDirection.rtl,
    );
    final mark = tester.getCenter(find.byType(CmBrandMark));
    final title = tester.getCenter(find.text('ModernSparkle'));
    expect(mark.dx, greaterThan(title.dx));
    final icon = tester.getCenter(find.byIcon(Icons.hub_outlined));
    final chevrons = find.byIcon(Icons.chevron_right);
    expect(chevrons, findsWidgets);
    expect(icon.dx, greaterThan(tester.getCenter(chevrons.first).dx));
    expect(tester.takeException(), isNull);
  });
}
