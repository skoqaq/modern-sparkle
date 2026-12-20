import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:clashmodern/main.dart';
import 'package:clashmodern/src/core/app_state.dart';

import 'mocks.dart';

const _outPrefix = '../../dist/screenshots/android';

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
}
