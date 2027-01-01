@Tags(['golden'])
library;

// Mobile golden captures for the V-UI-AUDIT milestone, plus small-screen,
// large-font, and RTL variants.
//
// Generate / refresh the PNGs:
//   flutter test --update-goldens test/golden_mobile_test.dart
// Verify against committed goldens (runs as part of `flutter test`):
//   flutter test test/golden_mobile_test.dart
//
// Output stays inside ClashModern/dist/screenshots/mobile/ (R-GOLDEN-PATH-BOUNDARY):
//   mobile-390x844-<theme>-<page>.png
//   mobile-320x568-light-<page>.png
//   mobile-390x844-largefont-light-<page>.png
//   mobile-390x844-rtl-light-<page>.png
// Covers all 8 pages in light and dark, including the Live (Connections/
// Logs/Rules) and More (Settings/Core) segmented tabs, plus the actionable
// disconnected banner and empty-state renders.
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:clashmodern/main.dart';
import 'package:clashmodern/src/core/app_state.dart';

import 'mocks.dart';

const _mobileDir = '../../dist/screenshots/mobile';
const _outPrefix = '$_mobileDir/mobile-390x844';

Future<void> _loadFonts() async {
  await (FontLoader(
    'MiSans',
  )..addFont(rootBundle.load('assets/MiSansVF.ttf'))).load();
  await (FontLoader(
    'MaterialIcons',
  )..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'))).load();
}

void main() {
  setUpAll(() async {
    await _loadFonts();
  });

  Future<void> capture(WidgetTester tester, String name) async {
    await expectLater(
      find.byType(ClashModernApp),
      matchesGoldenFile('$_outPrefix-$name.png'),
    );
    expect(tester.takeException(), isNull);
  }

  group('mobile goldens light', () {
    const pages = {
      'general': null,
      'proxies': null,
      'profiles': null,
      'connections': null,
      'logs': null,
      'rules': null,
      'settings': null,
      'core': null,
    };
    for (final entry in pages.entries) {
      testWidgets('golden ${entry.key}', (tester) async {
        final h = await Harness.boot(
          tester,
          size: const Size(390, 844),
          dpr: 2.0,
          android: true,
        );
        final page = {
          'general': AppPage.general,
          'proxies': AppPage.proxies,
          'profiles': AppPage.profiles,
          'connections': AppPage.connections,
          'logs': AppPage.logs,
          'rules': AppPage.rules,
          'settings': AppPage.settings,
          'core': AppPage.core,
        }[entry.key]!;
        // The hub only yields on a real page change, so hop through Proxies
        // first when the target is the boot page.
        await h.app.selectPage(AppPage.proxies);
        await h.app.selectPage(page);
        await tester.pumpAndSettle();
        await capture(tester, 'light-${entry.key}');
      });
    }

    testWidgets('golden hub', (tester) async {
      await Harness.boot(
        tester,
        size: const Size(390, 844),
        dpr: 2.0,
        android: true,
      );
      await tester.pumpAndSettle();
      expect(find.text('ModernSparkle'), findsOneWidget);
      await capture(tester, 'light-hub');
    });

    testWidgets('golden disconnected banner', (tester) async {
      await Harness.boot(
        tester,
        size: const Size(390, 844),
        dpr: 2.0,
        android: true,
        failMethods: {'traffic-totals'},
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('error-banner')), findsOneWidget);
      await capture(tester, 'light-error-banner');
    });

    testWidgets('golden empty profiles', (tester) async {
      final h = await Harness.boot(
        tester,
        size: const Size(390, 844),
        dpr: 2.0,
        android: true,
        empty: true,
      );
      await h.app.selectPage(AppPage.profiles);
      await tester.pumpAndSettle();
      expect(find.text('No profiles yet'), findsOneWidget);
      await capture(tester, 'light-empty-profiles');
    });
  });

  group('mobile goldens dark', () {
    for (final entry in {
      'general': AppPage.general,
      'proxies': AppPage.proxies,
      'profiles': AppPage.profiles,
      'connections': AppPage.connections,
      'logs': AppPage.logs,
      'rules': AppPage.rules,
      'settings': AppPage.settings,
      'core': AppPage.core,
    }.entries) {
      testWidgets('golden ${entry.key}', (tester) async {
        final h = await Harness.boot(
          tester,
          size: const Size(390, 844),
          dpr: 2.0,
          android: true,
          dark: true,
        );
        await h.app.selectPage(AppPage.proxies);
        await h.app.selectPage(entry.value);
        await tester.pumpAndSettle();
        await capture(tester, 'dark-${entry.key}');
      });
    }

    testWidgets('golden disconnected banner', (tester) async {
      await Harness.boot(
        tester,
        size: const Size(390, 844),
        dpr: 2.0,
        android: true,
        dark: true,
        failMethods: {'traffic-totals'},
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('error-banner')), findsOneWidget);
      await capture(tester, 'dark-error-banner');
    });

    testWidgets('golden empty proxies', (tester) async {
      final h = await Harness.boot(
        tester,
        size: const Size(390, 844),
        dpr: 2.0,
        android: true,
        dark: true,
        empty: true,
      );
      await h.app.selectPage(AppPage.proxies);
      await tester.pumpAndSettle();
      expect(find.text('No proxy groups in active profile'), findsOneWidget);
      await capture(tester, 'dark-empty-proxies');
    });
  });

  group('mobile goldens small-screen 320x568', () {
    testWidgets('golden hub', (tester) async {
      await Harness.boot(
        tester,
        size: const Size(320, 568),
        dpr: 2.0,
        android: true,
      );
      await tester.pumpAndSettle();
      expect(find.text('ModernSparkle'), findsOneWidget);
      expect(find.byKey(const ValueKey('hub-status')), findsOneWidget);
      await expectLater(
        find.byType(ClashModernApp),
        matchesGoldenFile('$_mobileDir/mobile-320x568-light-hub.png'),
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('golden proxies', (tester) async {
      final h = await Harness.boot(
        tester,
        size: const Size(320, 568),
        dpr: 2.0,
        android: true,
      );
      await h.app.selectPage(AppPage.proxies);
      await tester.pumpAndSettle();
      await expectLater(
        find.byType(ClashModernApp),
        matchesGoldenFile('$_mobileDir/mobile-320x568-light-proxies.png'),
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('golden connections uses sort dropdown', (tester) async {
      final h = await Harness.boot(
        tester,
        size: const Size(320, 568),
        dpr: 2.0,
        android: true,
      );
      await h.app.selectPage(AppPage.connections);
      await tester.pumpAndSettle();
      expect(find.text('Close All'), findsOneWidget);
      expect(
        find.text('Upload Speed'),
        findsNothing,
        reason: 'sort chips must collapse on a 320dp phone',
      );
      await expectLater(
        find.byType(ClashModernApp),
        matchesGoldenFile('$_mobileDir/mobile-320x568-light-connections.png'),
      );
      expect(tester.takeException(), isNull);
    });
  });

  group('mobile goldens large-font 1.3', () {
    testWidgets('golden hub', (tester) async {
      await Harness.boot(
        tester,
        size: const Size(390, 844),
        dpr: 2.0,
        android: true,
        textScale: 1.3,
      );
      await tester.pumpAndSettle();
      final context = tester.element(find.byType(ClashModernApp));
      expect(MediaQuery.textScalerOf(context).scale(1.0), 1.3);
      expect(find.text('ModernSparkle'), findsOneWidget);
      await expectLater(
        find.byType(ClashModernApp),
        matchesGoldenFile('$_mobileDir/mobile-390x844-largefont-light-hub.png'),
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('golden connections', (tester) async {
      final h = await Harness.boot(
        tester,
        size: const Size(390, 844),
        dpr: 2.0,
        android: true,
        textScale: 1.3,
      );
      await h.app.selectPage(AppPage.connections);
      await tester.pumpAndSettle();
      expect(find.text('Close All'), findsOneWidget);
      await expectLater(
        find.byType(ClashModernApp),
        matchesGoldenFile(
          '$_mobileDir/mobile-390x844-largefont-light-connections.png',
        ),
      );
      expect(tester.takeException(), isNull);
    });
  });

  group('mobile goldens RTL', () {
    testWidgets('golden hub', (tester) async {
      final h = await Harness.boot(
        tester,
        size: const Size(390, 844),
        dpr: 2.0,
        android: true,
        rtl: true,
      );
      await tester.pumpAndSettle();
      expect(
        Directionality.of(tester.element(find.byType(AppShell))),
        TextDirection.rtl,
      );
      expect(find.text('ModernSparkle'), findsOneWidget);
      await expectLater(
        h.goldenFinder,
        matchesGoldenFile('$_mobileDir/mobile-390x844-rtl-light-hub.png'),
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('golden proxies', (tester) async {
      final h = await Harness.boot(
        tester,
        size: const Size(390, 844),
        dpr: 2.0,
        android: true,
        rtl: true,
      );
      await h.app.selectPage(AppPage.proxies);
      await tester.pumpAndSettle();
      expect(
        Directionality.of(tester.element(find.byType(AppShell))),
        TextDirection.rtl,
      );
      await expectLater(
        h.goldenFinder,
        matchesGoldenFile('$_mobileDir/mobile-390x844-rtl-light-proxies.png'),
      );
      expect(tester.takeException(), isNull);
    });
  });
}
