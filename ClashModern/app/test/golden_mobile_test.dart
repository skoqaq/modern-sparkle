// Mobile (390x844 @2x) golden captures for the V-UI-AUDIT milestone.
//
// Generate / refresh the PNGs:
//   flutter test --update-goldens test/golden_mobile_test.dart
// Verify against committed goldens (runs as part of `flutter test`):
//   flutter test test/golden_mobile_test.dart
//
// Output: ClashModern/dist/screenshots/mobile/mobile-390x844-<theme>-<page>.png
// Covers all 8 pages in light and dark, including the Live (Connections/
// Logs/Rules) and More (Settings/Core) segmented tabs, plus the actionable
// disconnected banner and empty-state renders.
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:clashmodern/main.dart';
import 'package:clashmodern/src/core/app_state.dart';

import 'mocks.dart';

const _outPrefix = '../../dist/screenshots/mobile/mobile-390x844';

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
      expect(find.text('ClashModern'), findsOneWidget);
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
}
